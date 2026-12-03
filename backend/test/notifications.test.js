const assert = require('node:assert/strict');
const { test } = require('node:test');
const { createServer } = require('node:http');
const express = require('express');
const jwt = require('jsonwebtoken');
const { createNotificationHandlers, emitNotification, insertNotification } = require('../notifications');
const { requireAuth } = require('../auth');

function response() {
    return {
        statusCode: 200,
        status(code) { this.statusCode = code; return this; },
        json(body) { this.body = body; return this; },
    };
}

function request({ sub = '42', params = {}, query = {} } = {}) {
    return { auth: { sub }, params, query };
}

test('notification insertion is deduplicated and uses the related authenticated entity', async () => {
    const calls = [];
    const pool = {
        async query(sql, values) {
            calls.push({ sql, values });
            return { rows: [{ id: '18', recipient_user_id: '42', type: 'booking_request' }] };
        },
    };
    const created = await insertNotification(pool, {
        recipientUserId: 42,
        type: 'booking_request',
        title: 'New booking request',
        message: 'A new booking request arrived.',
        relatedEntityType: 'booking',
        relatedEntityId: 7,
        relatedTutorId: 3,
    });

    assert.equal(calls.length, 1);
    assert.match(calls[0].sql, /ON CONFLICT[\s\S]*DO NOTHING/);
    assert.deepEqual(calls[0].values, [
        42,
        'booking_request',
        'New booking request',
        'A new booking request arrived.',
        'booking',
        7,
        3,
    ]);
    assert.equal(created.id, '18');

    const duplicatePool = { async query() { return { rows: [] }; } };
    assert.equal(await insertNotification(duplicatePool, {
        recipientUserId: 42,
        type: 'booking_request',
        title: 'New booking request',
        message: 'A new booking request arrived.',
        relatedEntityType: 'booking',
        relatedEntityId: 7,
    }), null);
});

test('notification list is scoped to the JWT subject and uses cursor pagination', async () => {
    const calls = [];
    const pool = {
        async query(sql, values) {
            calls.push({ sql, values });
            return {
                rows: [
                    { id: '9', title: 'Newest', is_read: false },
                    { id: '8', title: 'Older', is_read: true },
                ],
            };
        },
    };
    const handlers = createNotificationHandlers(pool);
    const res = response();
    await handlers.list(request({ sub: '43', query: { limit: '1', before: '10' } }), res);

    assert.equal(res.statusCode, 200);
    assert.equal(res.body.notifications.length, 1);
    assert.equal(res.body.notifications[0].id, '9');
    assert.equal(res.body.nextCursor, '9');
    assert.match(calls[0].sql, /recipient_user_id = \$1/);
    assert.deepEqual(calls[0].values, ['43', '10', 2]);
});

test('notification list rejects invalid pagination without querying', async () => {
    let queries = 0;
    const handlers = createNotificationHandlers({
        async query() { queries++; return { rows: [] }; },
    });
    const res = response();
    await handlers.list(request({ query: { limit: '51', before: '0' } }), res);
    assert.equal(res.statusCode, 400);
    assert.equal(queries, 0);
});

test('unread count is scoped to the JWT subject', async () => {
    let values;
    const handlers = createNotificationHandlers({
        async query(_sql, params) {
            values = params;
            return { rows: [{ count: 4 }] };
        },
    });
    const res = response();
    await handlers.unreadCount(request({ sub: '43' }), res);
    assert.equal(res.body.unreadCount, 4);
    assert.deepEqual(values, ['43']);
});

test('mark-read returns 404 for another user notification and updates owned notification', async () => {
    const calls = [];
    const handlers = createNotificationHandlers({
        async query(sql, values) {
            calls.push({ sql, values });
            return values[1] === '42'
                ? { rows: [{ id: '12', is_read: true }] }
                : { rows: [] };
        },
    });

    const otherUserResponse = response();
    await handlers.markRead(request({ sub: '43', params: { id: '12' } }), otherUserResponse);
    assert.equal(otherUserResponse.statusCode, 404);
    assert.deepEqual(calls[0].values, ['12', '43']);
    assert.match(calls[0].sql, /id = \$1 AND recipient_user_id = \$2/);

    const ownResponse = response();
    await handlers.markRead(request({ sub: '42', params: { id: '12' } }), ownResponse);
    assert.equal(ownResponse.statusCode, 200);
    assert.deepEqual(ownResponse.body.notification, { id: '12', is_read: true });
});

test('mark-all-read only updates unread notifications owned by the JWT subject', async () => {
    let values;
    let sql;
    const handlers = createNotificationHandlers({
        async query(statement, params) {
            sql = statement;
            values = params;
            return { rowCount: 2, rows: [] };
        },
    });
    const res = response();
    await handlers.markAllRead(request({ sub: '43' }), res);
    assert.equal(res.body.updatedCount, 2);
    assert.match(sql, /recipient_user_id = \$1 AND is_read = FALSE/);
    assert.deepEqual(values, ['43']);
});

test('unauthenticated requests are rejected and notification events target the persisted recipient', () => {
    const res = response();
    requireAuth({ headers: {} }, res, () => assert.fail('Unauthenticated request passed'));
    assert.equal(res.statusCode, 401);

    const events = [];
    emitNotification({
        to(room) {
            return {
                emit(event, payload) { events.push({ room, event, payload }); },
            };
        },
    }, { id: '1', recipient_user_id: '43' });
    assert.deepEqual(events, [{
        room: 'user:43',
        event: 'notification:new',
        payload: { notification: { id: '1', recipient_user_id: '43' } },
    }]);
});

test('HTTP endpoints authenticate callers and cannot mark another user notification read', async (t) => {
    const previousSecret = process.env.JWT_SECRET;
    const secret = 'notification-test-secret-long-enough-for-jwt-signatures';
    process.env.JWT_SECRET = secret;
    const calls = [];
    const handlers = createNotificationHandlers({
        async query(sql, values) {
            calls.push({ sql, values });
            return { rows: [] };
        },
    });
    const app = express();
    app.get('/api/notifications/unread-count', requireAuth, handlers.unreadCount);
    app.patch('/api/notifications/:id/read', requireAuth, handlers.markRead);
    const server = createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    t.after(async () => {
        await new Promise((resolve) => server.close(resolve));
        if (previousSecret == null) delete process.env.JWT_SECRET;
        else process.env.JWT_SECRET = previousSecret;
    });
    const base = `http://127.0.0.1:${server.address().port}`;

    const unauthenticated = await fetch(`${base}/api/notifications/unread-count`);
    assert.equal(unauthenticated.status, 401);
    assert.equal(calls.length, 0);

    const token = jwt.sign(
        { role: 'student' },
        secret,
        {
            subject: '43',
            issuer: 'smarttutor-api',
            audience: 'smarttutor-app',
            expiresIn: '1h',
        }
    );
    const crossUser = await fetch(`${base}/api/notifications/12/read`, {
        method: 'PATCH',
        headers: { authorization: `Bearer ${token}` },
    });
    assert.equal(crossUser.status, 404);
    assert.deepEqual(calls[0].values, ['12', '43']);
});

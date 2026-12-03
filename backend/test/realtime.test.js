const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { afterEach, beforeEach, test } = require('node:test');
const jwt = require('jsonwebtoken');
const { Server } = require('socket.io');
const { io: connectSocket } = require('socket.io-client');
const { attachRealtimeHandlers } = require('../realtime');

const JWT_SECRET = 'test-jwt-secret-that-is-long-enough-for-tests';
const JWT_ISSUER = 'smarttutor-api';
const JWT_AUDIENCE = 'smarttutor-app';

let httpServer;
let io;
let url;
let clients;
let tutorIds;

beforeEach(async () => {
    clients = [];
    tutorIds = new Set([7]);
    httpServer = createServer();
    io = new Server(httpServer);

    const pool = {
        async query(sql, values) {
            assert.equal(sql, 'SELECT id FROM tutors WHERE id = $1');
            assert.equal(values.length, 1);
            return {
                rows: tutorIds.has(values[0]) ? [{ id: values[0] }] : [],
            };
        },
    };

    attachRealtimeHandlers(io, pool, JWT_SECRET);

    await new Promise((resolve, reject) => {
        httpServer.once('error', reject);
        httpServer.listen(0, '127.0.0.1', resolve);
    });

    url = `http://127.0.0.1:${httpServer.address().port}`;
});

afterEach(async () => {
    for (const client of clients) {
        client.disconnect();
    }

    await new Promise((resolve) => io.close(resolve));
});

test('accepts a valid JWT and derives user ID from its subject', async () => {
    const client = await connectWithAuth({ token: createToken('42') });
    const serverSocket = io.sockets.sockets.get(client.id);

    assert.ok(serverSocket);
    assert.equal(serverSocket.data.userId, 42);
    assert.ok(serverSocket.rooms.has('user:42'));
});

test('authenticated users join only their own private notification room', async () => {
    const first = await connectWithAuth({ token: createToken('42') });
    const second = await connectWithAuth({ token: createToken('43') });
    assert.ok(io.sockets.sockets.get(first.id).rooms.has('user:42'));
    assert.ok(!io.sockets.sockets.get(first.id).rooms.has('user:43'));
    assert.ok(io.sockets.sockets.get(second.id).rooms.has('user:43'));
    assert.ok(!io.sockets.sockets.get(second.id).rooms.has('user:42'));
});

test('rejects JWTs with invalid subjects', async () => {
    const invalidSubjects = [
        '0',
        '-1',
        '1.5',
        ' 42 ',
        '042',
        'abc',
        '9007199254740992',
    ];

    for (const subject of invalidSubjects) {
        const error = await connectionError({
            token: createToken(subject),
        });

        assert.match(error.message, /invalid authentication token/i, subject);
    }
});

test('rejects a missing JWT', async () => {
    const error = await connectionError({});

    assert.match(error.message, /token is required/i);
});

test('rejects an invalid JWT', async () => {
    const error = await connectionError({ token: 'not-a-valid-token' });

    assert.match(error.message, /invalid authentication token/i);
});

test('rejects an expired JWT', async () => {
    const token = jwt.sign(
        {},
        JWT_SECRET,
        {
            subject: '42',
            expiresIn: '-1s',
            issuer: JWT_ISSUER,
            audience: JWT_AUDIENCE,
        }
    );
    const error = await connectionError({ token });

    assert.match(error.message, /token has expired/i);
});

test('allows an authenticated client to join an existing tutor room', async () => {
    const client = await connectWithAuth({ token: createToken('42') });
    const response = await emitWithAck(client, 'tutor:join', 7);
    const roomMembers = io.sockets.adapter.rooms.get('tutor:7');

    assert.deepEqual(response, { success: true });
    assert.ok(roomMembers?.has(client.id));
});

test('rejects invalid tutor IDs and non-ID room payloads', async () => {
    const client = await connectWithAuth({ token: createToken('42') });

    for (const tutorId of [0, -1, '7', { tutorId: 7, room: 'admin' }]) {
        const response = await emitWithAck(client, 'tutor:join', tutorId);

        assert.equal(response.success, false);
        assert.equal(response.code, 'INVALID_TUTOR_ID');
    }

    assert.equal(io.sockets.adapter.rooms.has('tutor:7'), false);
    assert.equal(io.sockets.adapter.rooms.has('admin'), false);
});

test('rejects joining a tutor room when the tutor does not exist', async () => {
    tutorIds.clear();
    const client = await connectWithAuth({ token: createToken('42') });
    const response = await emitWithAck(client, 'tutor:join', 7);

    assert.equal(response.success, false);
    assert.equal(response.code, 'TUTOR_NOT_FOUND');
    assert.equal(io.sockets.adapter.rooms.has('tutor:7'), false);
});

test('does not expose a generic or arbitrary room-join event', async () => {
    const client = await connectWithAuth({ token: createToken('42') });
    const serverSocket = io.sockets.sockets.get(client.id);

    client.emit('room:join', 'tutor:7');
    client.emit('tutor:join', { room: 'tutor:7' });
    await new Promise((resolve) => setTimeout(resolve, 20));

    assert.equal(serverSocket.rooms.has('tutor:7'), false);
});

test('allows a client to leave its tutor room', async () => {
    const client = await connectWithAuth({ token: createToken('42') });
    const joined = await emitWithAck(client, 'tutor:join', 7);
    const left = await emitWithAck(client, 'tutor:leave', 7);
    const roomMembers = io.sockets.adapter.rooms.get('tutor:7');

    assert.deepEqual(joined, { success: true });
    assert.deepEqual(left, { success: true });
    assert.equal(roomMembers?.has(client.id) ?? false, false);
});

test('disconnect cleans up server socket and tutor room membership', async () => {
    const client = await connectWithAuth({ token: createToken('42') });
    const joinResponse = await emitWithAck(client, 'tutor:join', 7);
    const serverSocket = io.sockets.sockets.get(client.id);

    assert.deepEqual(joinResponse, { success: true });
    assert.ok(serverSocket?.rooms.has('tutor:7'));
    assert.ok(io.sockets.adapter.rooms.get('tutor:7')?.has(client.id));

    const disconnected = new Promise((resolve) => {
        serverSocket.once('disconnect', resolve);
    });
    client.disconnect();
    await disconnected;

    assert.equal(serverSocket.rooms.size, 0);
    assert.equal(io.sockets.sockets.has(client.id), false);
    assert.equal(io.sockets.adapter.rooms.has('tutor:7'), false);
});

function createToken(subject) {
    return jwt.sign(
        {},
        JWT_SECRET,
        {
            subject,
            expiresIn: '1h',
            issuer: JWT_ISSUER,
            audience: JWT_AUDIENCE,
        }
    );
}

function createClient(auth) {
    const client = connectSocket(url, {
        auth,
        forceNew: true,
        reconnection: false,
        transports: ['websocket'],
    });
    clients.push(client);
    return client;
}

function connectWithAuth(auth) {
    const client = createClient(auth);
    return new Promise((resolve, reject) => {
        client.once('connect', () => resolve(client));
        client.once('connect_error', reject);
    });
}

function connectionError(auth) {
    const client = createClient(auth);
    return new Promise((resolve, reject) => {
        client.once('connect_error', resolve);
        client.once('connect', () => reject(new Error('Unexpected connection')));
    });
}

function emitWithAck(client, eventName, payload) {
    return new Promise((resolve, reject) => {
        client.timeout(2000).emit(eventName, payload, (error, response) => {
            if (error) {
                reject(error);
                return;
            }
            resolve(response);
        });
    });
}

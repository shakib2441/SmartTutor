const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { test } = require('node:test');
const express = require('express');
const jwt = require('jsonwebtoken');
const { requireAuth } = require('../auth');
const { createTutorProfileHandler } = require('../tutor-profiles');

function response() {
    return {
        statusCode: 200,
        status(code) { this.statusCode = code; return this; },
        json(body) { this.body = body; return this; },
    };
}

function request({ role = 'tutor', userId = 16, body = {} } = {}) {
    return { auth: { role, sub: String(userId) }, body };
}

const validProfile = {
    subject: 'Physics',
    class_level: 'Class 9',
    monthly_fee: 2500,
};

test('new tutor profile is owned by the authenticated tutor, ignoring body user_id', async () => {
    const calls = [];
    const pool = {
        async query(sql, values) {
            calls.push({ sql, values });
            if (sql.includes('FROM users')) return { rows: [{ full_name: 'Tutor Test', area: 'Test Area' }] };
            return { rows: [{ id: 31, user_id: values[0] }] };
        },
    };
    const res = response();
    await createTutorProfileHandler(pool)(request({ body: { ...validProfile, user_id: 999 } }), res);
    assert.equal(res.statusCode, 201);
    assert.equal(calls[0].values[0], 16);
    assert.match(calls[0].sql, /id = \$1 AND role = 'tutor'/);
    assert.equal(calls[1].values[0], 16);
    assert.equal(res.body.tutor.user_id, 16);
});

test('authenticated tutor profile route verifies JWT role and subject before creation', async () => {
    const previousSecret = process.env.JWT_SECRET;
    const secret = 'tutor-profile-route-test-secret-at-least-32-bytes';
    process.env.JWT_SECRET = secret;
    const insertValues = [];
    const pool = {
        async query(sql, values) {
            if (sql.includes('FROM users')) return { rows: [{ full_name: 'Tutor Test', area: 'Test Area' }] };
            insertValues.push(values);
            return { rows: [{ id: 31, user_id: values[0] }] };
        },
    };
    const app = express();
    app.use(express.json());
    app.post('/api/tutors/me', requireAuth, createTutorProfileHandler(pool));
    const server = createServer(app);

    try {
        await new Promise((resolve, reject) => {
            server.once('error', reject);
            server.listen(0, '127.0.0.1', resolve);
        });
        const baseUrl = `http://127.0.0.1:${server.address().port}/api/tutors/me`;
        const makeToken = (id, role) => jwt.sign({ role }, secret, {
            subject: String(id),
            issuer: 'smarttutor-api',
            audience: 'smarttutor-app',
            expiresIn: '1m',
        });
        const tutorResponse = await fetch(baseUrl, {
            method: 'POST',
            headers: {
                Authorization: `Bearer ${makeToken(16, 'tutor')}`,
                'Content-Type': 'application/json',
            },
            body: JSON.stringify({ ...validProfile, user_id: 999 }),
        });
        assert.equal(tutorResponse.status, 201);
        assert.equal(insertValues.length, 1);
        assert.equal(insertValues[0][0], 16);

        const studentResponse = await fetch(baseUrl, {
            method: 'POST',
            headers: {
                Authorization: `Bearer ${makeToken(12, 'student')}`,
                'Content-Type': 'application/json',
            },
            body: JSON.stringify(validProfile),
        });
        assert.equal(studentResponse.status, 403);
        assert.equal(insertValues.length, 1);

        const unsafeSubjectResponse = await fetch(baseUrl, {
            method: 'POST',
            headers: {
                Authorization: `Bearer ${makeToken('9007199254740992', 'tutor')}`,
                'Content-Type': 'application/json',
            },
            body: JSON.stringify(validProfile),
        });
        assert.equal(unsafeSubjectResponse.status, 401);
        assert.equal(insertValues.length, 1);

        const missingTokenResponse = await fetch(baseUrl, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(validProfile),
        });
        assert.equal(missingTokenResponse.status, 401);
        assert.equal(insertValues.length, 1);
    } finally {
        await new Promise((resolve) => server.close(resolve));
        if (previousSecret === undefined) delete process.env.JWT_SECRET;
        else process.env.JWT_SECRET = previousSecret;
    }
});

test('student role cannot create a tutor profile', async () => {
    let queryCount = 0;
    const res = response();
    await createTutorProfileHandler({ async query() { queryCount++; return { rows: [] }; } })(
        request({ role: 'student', body: validProfile }),
        res,
    );
    assert.equal(res.statusCode, 403);
    assert.equal(queryCount, 0);
});

test('database role check prevents a tutor claim without a tutor user record', async () => {
    const calls = [];
    const res = response();
    await createTutorProfileHandler({
        async query(sql, values) { calls.push({ sql, values }); return { rows: [] }; },
    })(request({ userId: 12, body: validProfile }), res);
    assert.equal(res.statusCode, 404);
    assert.equal(calls.length, 1);
    assert.deepEqual(calls[0].values, [12]);
});

test('one-profile-per-tutor unique constraint is reported as a conflict', async () => {
    const pool = {
        async query(sql) {
            if (sql.includes('FROM users')) return { rows: [{ full_name: 'Tutor Test', area: 'Test Area' }] };
            const error = new Error('unique violation');
            error.code = '23505';
            throw error;
        },
    };
    const res = response();
    await createTutorProfileHandler(pool)(request({ body: validProfile }), res);
    assert.equal(res.statusCode, 409);
    assert.match(res.body.message, /already have a tutor profile/i);
});

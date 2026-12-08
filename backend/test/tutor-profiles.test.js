const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { test } = require('node:test');
const express = require('express');
const jwt = require('jsonwebtoken');
const { requireAuth } = require('../auth');
const {
    createTutorProfileHandler,
    createTutorProfileUpdateHandler,
} = require('../tutor-profiles');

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
const validUpdate = {
    subject: 'Physics',
    class_level: 'Class 9',
    location: 'Pahartali',
    monthly_fee: 2500,
    education: 'BSc Physics',
    experience_years: 4,
    teaching_mode: 'online',
    bio: 'Concept-focused lessons.',
    intro_video_url: 'https://youtu.be/aqz-KE-bpKQ',
    is_available: true,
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

function updatePool({ profileExists = true } = {}) {
    const calls = [];
    const client = {
        async query(sql, values = []) {
            calls.push({ sql, values });
            if (sql === 'BEGIN' || sql === 'COMMIT' || sql === 'ROLLBACK') {
                return { rows: [] };
            }
            if (sql.includes('FROM users') && sql.includes('FOR UPDATE')) {
                return { rows: [{ id: 16 }] };
            }
            if (sql.includes('FROM tutors') && sql.includes('FOR UPDATE')) {
                return { rows: profileExists ? [{ id: 31 }] : [] };
            }
            if (sql.startsWith('UPDATE tutors')) return { rows: [{ id: 31 }] };
            if (sql.startsWith('UPDATE users')) return { rows: [{ id: 16 }] };
            if (sql.includes('SELECT t.id, t.user_id')) {
                return { rows: [{
                    id: 31,
                    user_id: 16,
                    name: 'Tutor Test',
                    subject: 'Physics',
                    class_level: 'Class 9',
                    location: 'Pahartali',
                    monthly_fee: '2500',
                    is_available: true,
                    education: 'BSc Physics',
                    experience_years: 4,
                    bio: 'Concept-focused lessons.',
                    intro_video_url: 'https://youtu.be/aqz-KE-bpKQ',
                    teaching_mode: 'online',
                }] };
            }
            throw new Error(`Unexpected query: ${sql}`);
        },
        release() {},
    };
    return {
        calls,
        pool: { async connect() { return client; } },
    };
}

test('authenticated tutor updates only the profile linked to the JWT subject', async () => {
    const ctx = updatePool();
    const res = response();
    await createTutorProfileUpdateHandler(ctx.pool)(
        request({ body: { ...validUpdate, user_id: 999, tutor_id: 999 } }),
        res
    );

    assert.equal(res.statusCode, 200);
    assert.equal(res.body.tutor.id, 31);
    assert.equal(res.body.tutor.bio, validUpdate.bio);
    const tutorUpdate = ctx.calls.find((call) => call.sql.startsWith('UPDATE tutors'));
    assert.match(tutorUpdate.sql, /WHERE id = \$10\s+AND user_id = \$11/);
    assert.deepEqual(tutorUpdate.values, [
        'Physics',
        'Class 9',
        'Pahartali',
        2500,
        'BSc Physics',
        4,
        'Concept-focused lessons.',
        'https://youtu.be/aqz-KE-bpKQ',
        true,
        31,
        16,
    ]);
    const userUpdate = ctx.calls.find((call) => call.sql.startsWith('UPDATE users'));
    assert.deepEqual(userUpdate.values, ['Pahartali', 'online', 16]);
    assert.equal(ctx.calls.at(-1).sql, 'COMMIT');
});

test('tutor profile update rejects student roles, invalid fields, and missing profiles', async () => {
    let connected = false;
    const pool = {
        async connect() {
            connected = true;
            throw new Error('unexpected connection');
        },
    };
    const student = response();
    await createTutorProfileUpdateHandler(pool)(
        request({ role: 'student', body: validUpdate }),
        student
    );
    assert.equal(student.statusCode, 403);
    assert.equal(connected, false);

    const invalid = response();
    await createTutorProfileUpdateHandler(pool)(
        request({ body: { ...validUpdate, monthly_fee: 2500.5 } }),
        invalid
    );
    assert.equal(invalid.statusCode, 400);
    assert.equal(connected, false);

    const badVideo = response();
    await createTutorProfileUpdateHandler(pool)(
        request({ body: { ...validUpdate, intro_video_url: 'https://video.example/watch' } }),
        badVideo
    );
    assert.equal(badVideo.statusCode, 400);
    assert.equal(connected, false);

    const missingContext = updatePool({ profileExists: false });
    const missing = response();
    await createTutorProfileUpdateHandler(missingContext.pool)(
        request({ body: validUpdate }),
        missing
    );
    assert.equal(missing.statusCode, 404);
    assert.equal(missingContext.calls.at(-1).sql, 'ROLLBACK');
    assert.equal(missingContext.calls.some((call) => call.sql.startsWith('UPDATE tutors')), false);
});

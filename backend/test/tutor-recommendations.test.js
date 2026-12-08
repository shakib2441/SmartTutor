const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { test } = require('node:test');
const express = require('express');
const jwt = require('jsonwebtoken');
const { requireAuth } = require('../auth');
const {
    createTutorRecommendationsHandler,
    rankTutors,
} = require('../tutor-recommendations');

function tutor(id, overrides = {}) {
    return {
        id,
        name: `Tutor ${id}`,
        subject: 'Physics',
        class_level: 'Class 10',
        location: 'Khulshi, Chattogram',
        monthly_fee: '3500',
        rating: '4.8',
        review_count: 12,
        is_available: true,
        teaching_mode: 'online',
        ...overrides,
    };
}

function response() {
    return {
        statusCode: 200,
        status(code) { this.statusCode = code; return this; },
        json(body) { this.body = body; return this; },
    };
}

function request(query = {}, role = 'student') {
    return { auth: { role, sub: '7' }, query };
}

test('ranks compatible available tutors first with factual match reasons', () => {
    const compatible = tutor(1);
    const weaker = tutor(2, {
        subject: 'Biology',
        class_level: 'Class 9',
        location: 'Agrabad',
        monthly_fee: '7000',
        rating: '4.2',
        review_count: 2,
        teaching_mode: 'offline',
    });
    const unavailable = tutor(3, { is_available: false });
    const preferences = {
        subject: 'Physics',
        classLevel: 'Class 10',
        location: 'Khulshi',
        mode: 'online',
        minFee: null,
        maxFee: 4000,
    };

    const result = rankTutors([weaker, unavailable, compatible], preferences);

    assert.deepEqual(result.map((entry) => entry.tutor.id), [1, 2]);
    assert.ok(result[0].score > 90);
    assert.ok(result[0].reasons.includes('Matches your Physics subject'));
    assert.ok(result[0].reasons.includes('Teaches Class 10'));
    assert.ok(result[0].reasons.includes('Nearby your preferred area (Khulshi)'));
    assert.ok(result[0].reasons.includes('Fits your monthly fee preference'));
    assert.ok(result[0].reasons.includes('Rated 4.8/5 from 12 reviews'));
});

test('recognizes mode and partial fee compatibility and handles empty candidates', () => {
    const ranked = rankTutors(
        [tutor(1, { teaching_mode: 'both', monthly_fee: '4500' })],
        {
            subject: null,
            classLevel: null,
            location: null,
            mode: 'online',
            minFee: null,
            maxFee: 4000,
        }
    );

    assert.ok(ranked[0].reasons.includes('Offers online lessons'));
    assert.ok(ranked[0].reasons.includes('Close to your monthly fee preference'));
    assert.deepEqual(rankTutors([], {}), []);
});

test('matches a preferred class level in a tutor comma-separated list', () => {
    const [recommendation] = rankTutors(
        [tutor(1, { class_level: 'Class 9, Class 10' })],
        {
            subject: null,
            classLevel: 'Class 10',
            location: null,
            mode: null,
            minFee: null,
            maxFee: null,
        }
    );

    assert.ok(recommendation.reasons.includes('Teaches Class 10'));
});

test('does not claim matches or review evidence for missing tutor attributes', () => {
    const [recommendation] = rankTutors(
        [tutor(1, {
            subject: null,
            location: null,
            rating: 0,
            review_count: 0,
        })],
        {
            subject: 'Physics',
            classLevel: null,
            location: 'Khulshi',
            mode: null,
            minFee: null,
            maxFee: null,
        }
    );

    assert.ok(!recommendation.reasons.some((reason) => /Physics|Khulshi|Rated/.test(reason)));
    assert.ok(recommendation.reasons.includes('Currently available'));
});

test('handler uses student profile preferences, accepts valid overrides, and limits results', async () => {
    const calls = [];
    const handler = createTutorRecommendationsHandler({
        async query(sql, values) {
            calls.push({ sql, values });
            if (sql.includes('FROM users')) {
                return { rows: [{ area: 'Khulshi', grade: 'Class 10', teaching_mode: 'online' }] };
            }
            return { rows: [tutor(1)] };
        },
    });
    const res = response();

    await handler(request({ subject: 'Physics', max_fee: '4000', limit: '5' }), res);

    assert.equal(res.statusCode, 200);
    assert.deepEqual(calls[0].values, [7]);
    assert.match(calls[1].sql, /WHERE t\.is_available = TRUE/);
    assert.match(calls[1].sql, /t\.bio/);
    assert.doesNotMatch(calls[1].sql, /tutor_comments|comment_text/i);
    assert.equal(res.body.preferences.location, 'Khulshi');
    assert.equal(res.body.preferences.classLevel, 'Class 10');
    assert.ok(res.body.recommendations[0].score > 90);
    assert.equal(res.body.recommendations.length, 1);
});

test('handler rejects invalid preferences and tutor accounts before querying', async (t) => {
    for (const query of [
        { subject: '' },
        { class_level: 'x'.repeat(31) },
        { mode: 'hybrid' },
        { min_fee: '-1' },
        { min_fee: '5000', max_fee: '4000' },
        { limit: '21' },
    ]) {
        await t.test(JSON.stringify(query), async () => {
            let queryCount = 0;
            const res = response();
            await createTutorRecommendationsHandler({
                async query() { queryCount++; return { rows: [] }; },
            })(request(query), res);
            assert.equal(res.statusCode, 400);
            assert.equal(queryCount, 0);
        });
    }

    let queryCount = 0;
    const res = response();
    await createTutorRecommendationsHandler({
        async query() { queryCount++; return { rows: [] }; },
    })(request({}, 'tutor'), res);
    assert.equal(res.statusCode, 403);
    assert.equal(queryCount, 0);
});

test('requires a matching student account in the database', async () => {
    const calls = [];
    const res = response();
    await createTutorRecommendationsHandler({
        async query(sql) {
            calls.push(sql);
            return { rows: [] };
        },
    })(request(), res);

    assert.equal(res.statusCode, 403);
    assert.equal(calls.length, 1);
    assert.match(calls[0], /role = 'student'/);
});

test('handler returns no recommendations when no tutors are available', async () => {
    const handler = createTutorRecommendationsHandler({
        async query(sql) {
            if (sql.includes('FROM users')) {
                return { rows: [{ area: null, grade: null, teaching_mode: null }] };
            }
            return { rows: [tutor(1, { is_available: false })] };
        },
    });
    const res = response();

    await handler(request(), res);

    assert.equal(res.statusCode, 200);
    assert.deepEqual(res.body.recommendations, []);
});

test('database failures are reported as server errors', async () => {
    const handler = createTutorRecommendationsHandler({
        async query() { throw new Error('database unavailable'); },
    });
    const res = response();

    await handler(request(), res);

    assert.equal(res.statusCode, 500);
    assert.equal(res.body.success, false);
});

test('JWT authentication is required and only student JWTs can recommend', async () => {
    const previousSecret = process.env.JWT_SECRET;
    const secret = 'recommendation-route-test-secret-at-least-32-bytes';
    process.env.JWT_SECRET = secret;
    let queryCount = 0;
    const app = express();
    app.get(
        '/api/tutors/recommendations',
        requireAuth,
        createTutorRecommendationsHandler({
            async query(sql) {
                queryCount++;
                if (sql.includes('FROM users')) {
                    return { rows: [{ area: null, grade: null, teaching_mode: null }] };
                }
                return { rows: [] };
            },
        })
    );
    const server = createServer(app);

    try {
        await new Promise((resolve, reject) => {
            server.once('error', reject);
            server.listen(0, '127.0.0.1', resolve);
        });
        const url = `http://127.0.0.1:${server.address().port}/api/tutors/recommendations`;
        const makeToken = (role) => jwt.sign({ role }, secret, {
            subject: '7',
            issuer: 'smarttutor-api',
            audience: 'smarttutor-app',
            expiresIn: '1m',
        });

        const anonymous = await fetch(url);
        assert.equal(anonymous.status, 401);
        assert.equal(queryCount, 0);

        const tutorResponse = await fetch(url, {
            headers: { Authorization: `Bearer ${makeToken('tutor')}` },
        });
        assert.equal(tutorResponse.status, 403);
        assert.equal(queryCount, 0);

        const studentResponse = await fetch(url, {
            headers: { Authorization: `Bearer ${makeToken('student')}` },
        });
        assert.equal(studentResponse.status, 200);
        assert.deepEqual((await studentResponse.json()).recommendations, []);
        assert.equal(queryCount, 2);
    } finally {
        await new Promise((resolve) => server.close(resolve));
        if (previousSecret === undefined) delete process.env.JWT_SECRET;
        else process.env.JWT_SECRET = previousSecret;
    }
});

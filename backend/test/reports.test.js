const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { inflateSync } = require('node:zlib');
const express = require('express');
const jwt = require('jsonwebtoken');
const { test } = require('node:test');
const { requireAuth } = require('../auth');
const { createReportHandlers } = require('../reports');

const TEST_SECRET = 'reports-test-secret-with-at-least-thirty-two-characters';
const previousSecret = process.env.JWT_SECRET;
process.env.JWT_SECRET = TEST_SECRET;
test.after(() => {
    if (previousSecret === undefined) delete process.env.JWT_SECRET;
    else process.env.JWT_SECRET = previousSecret;
});

function createPool(overrides = {}) {
    const calls = [];
    return {
        calls,
        async query(sql, values) {
            calls.push({ sql, values });
            if (overrides.query) return overrides.query(sql, values);
            if (sql.includes('WITH grouped AS')) {
                return { rows: [{ month: '2026-03-01', status: 'accepted', total: '4' }] };
            }
            if (sql.includes('FROM bookings b')) {
                return {
                    rows: [{
                        id: '18',
                        subject: 'Mathematics',
                        requested_date: '2026-03-12',
                        requested_time: '5:00 PM',
                        status: 'pending',
                        student_name: 'Student Example',
                        tutor_name: 'Tutor Example',
                    }],
                };
            }
            if (sql.includes('FROM users') && sql.includes('SELECT full_name')) {
                return {
                    rows: [{
                        full_name: 'Student Example',
                        email: 'student@example.test',
                        username: 'student1',
                        created_at: new Date('2025-01-02T03:04:05.000Z'),
                        password_hash: 'DO_NOT_INCLUDE_THIS',
                        auth_token: 'DO_NOT_INCLUDE_THIS_EITHER',
                    }],
                };
            }
            if (sql.includes('FROM tutors t')) {
                return {
                    rows: [{
                        id: 8,
                        name: 'Tutor Example',
                        subject: 'Mathematics',
                        class_level: 'Class 10',
                        education: 'BSc Mathematics',
                        experience_years: 5,
                        location: 'Dhaka',
                        monthly_fee: '6000',
                        is_available: true,
                    }],
                };
            }
            throw new Error(`Unexpected report query: ${sql}`);
        },
    };
}

async function setup(t, pool) {
    const app = express();
    const handlers = createReportHandlers(pool);
    app.get('/api/reports/tutors.pdf', requireAuth, handlers.tutors);
    app.get('/api/reports/students/me.pdf', requireAuth, handlers.student);
    app.get('/api/reports/bookings.pdf', requireAuth, handlers.bookings);
    app.get(
        '/api/reports/bookings/monthly-summary.pdf',
        requireAuth,
        handlers.monthlyBookings
    );
    const server = createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    t.after(async () => {
        server.closeAllConnections();
        await new Promise((resolve) => server.close(resolve));
    });

    return {
        baseUrl: `http://127.0.0.1:${server.address().port}`,
        tokenFor(role, userId = 42) {
            return jwt.sign(
                { role },
                TEST_SECRET,
                {
                    subject: String(userId),
                    issuer: 'smarttutor-api',
                    audience: 'smarttutor-app',
                }
            );
        },
    };
}

async function request(baseUrl, path, token) {
    const response = await fetch(`${baseUrl}${path}`, {
        headers: token ? { Authorization: `Bearer ${token}` } : {},
    });
    return {
        status: response.status,
        contentType: response.headers.get('content-type'),
        contentDisposition: response.headers.get('content-disposition'),
        body: Buffer.from(await response.arrayBuffer()),
    };
}

function extractPdfText(pdf) {
      const source = pdf.toString('latin1');
      const textStreams = [];
      let searchFrom = 0;
      while (true) {
          const streamIndex = source.indexOf('stream\n', searchFrom);
          if (streamIndex < 0) break;
          const objectStart = source.lastIndexOf(' obj', streamIndex);
          const dictionaryStart = source.indexOf('<<', objectStart);
          const dictionary = source.slice(dictionaryStart, streamIndex);
          const length = Number(dictionary.match(/\/Length\s+(\d+)/)?.[1]);
          if (!Number.isSafeInteger(length)) break;
          const dataStart = streamIndex + 'stream\n'.length;
          const data = pdf.subarray(dataStart, dataStart + length);
          const decoded = dictionary.includes('/FlateDecode')
              ? inflateSync(data)
              : data;
          textStreams.push(decoded.toString('latin1'));
          const endStream = source.indexOf('\nendstream', dataStart + length);
          searchFrom = endStream < 0
              ? dataStart + length
              : endStream + '\nendstream'.length;
      }
      return textStreams.flatMap((stream) =>
          [...stream.matchAll(/<([0-9a-f]+)>/gi)]
              .map((match) => Buffer.from(match[1], 'hex').toString('latin1'))
      ).join('');
}

test('report endpoints require JWT authentication', async (t) => {
    const pool = createPool();
    const server = await setup(t, pool);
    const result = await request(server.baseUrl, '/api/reports/tutors.pdf');
    assert.equal(result.status, 401);
    assert.equal(pool.calls.length, 0);
});

test('student tutor report contains available database tutor data as a PDF', async (t) => {
    const pool = createPool();
    const server = await setup(t, pool);
    const result = await request(
        server.baseUrl,
        '/api/reports/tutors.pdf',
        server.tokenFor('student')
    );

    assert.equal(result.status, 200);
    assert.match(result.contentType, /application\/pdf/);
    assert.match(result.contentDisposition, /inline; filename="smarttutor-tutors\.pdf"/);
    assert.match(result.body.toString('latin1'), /^%PDF-/);
    assert.match(result.body.toString('latin1'), /SmartTutor - Tutor Report/);
    assert.match(extractPdfText(result.body), /Mathematics/);
    assert.match(extractPdfText(result.body), /Page 1/);
    assert.match(pool.calls[0].sql, /t\.is_available IS TRUE/);
    assert.match(pool.calls[0].sql, /viewer\.role = 'student'/);
    assert.match(pool.calls[0].sql, /LIMIT \$3/);
});

test('tutor report is scoped to the authenticated tutor profile', async (t) => {
    const pool = createPool();
    const server = await setup(t, pool);
    const result = await request(
        server.baseUrl,
        '/api/reports/tutors.pdf',
        server.tokenFor('tutor', 73)
    );

    assert.equal(result.status, 200);
    assert.match(pool.calls[0].sql, /t\.user_id = \$1/);
    assert.deepEqual(pool.calls[0].values, [73, 0, 250]);
});

test('large tutor reports use keyset pages and include later PDF pages', async (t) => {
    const firstPage = Array.from({ length: 250 }, (_, index) => ({
        id: index + 1,
        name: `Tutor ${index + 1}`,
        subject: 'Mathematics',
        class_level: 'Class 10',
        education: 'BSc Mathematics',
        experience_years: 5,
        location: 'Dhaka',
        monthly_fee: '6000',
        is_available: true,
    }));
    const pool = createPool({
        async query(_sql, values) {
            return {
                rows: values[0] === 0
                    ? firstPage
                    : [{
                        ...firstPage[0],
                        id: 251,
                        name: 'Final Tutor',
                    }],
            };
        },
    });
    const server = await setup(t, pool);
    const result = await request(
        server.baseUrl,
        '/api/reports/tutors.pdf',
        server.tokenFor('student')
    );

    assert.equal(result.status, 200);
    assert.equal(pool.calls.length, 2);
    assert.deepEqual(pool.calls.map((call) => call.values), [
        [0, 42, 250],
        [250, 42, 250],
    ]);
    assert.match(extractPdfText(result.body), /Page 2/);
});

test('student report is self-scoped and excludes authentication data', async (t) => {
    const pool = createPool();
    const server = await setup(t, pool);
    const result = await request(
        server.baseUrl,
        '/api/reports/students/me.pdf',
        server.tokenFor('student', 58)
    );
    const pdf = result.body.toString('latin1');
    const text = extractPdfText(result.body);

    assert.equal(result.status, 200);
    assert.match(pdf, /^%PDF-/);
    assert.match(pdf, /SmartTutor - Student Report/);
    assert.match(text, /student@example\.test/);
    assert.doesNotMatch(text, /DO_NOT_INCLUDE_THIS|auth_token|password_hash/i);
    assert.deepEqual(pool.calls[0].values, [58]);
    assert.match(pool.calls[0].sql, /id = \$1 AND role = 'student'/);
    assert.doesNotMatch(pool.calls[0].sql, /password|token|secret|phone/i);
});

test('tutors cannot retrieve student reports', async (t) => {
    const pool = createPool();
    const server = await setup(t, pool);
    const result = await request(
        server.baseUrl,
        '/api/reports/students/me.pdf',
        server.tokenFor('tutor')
    );

    assert.equal(result.status, 403);
    assert.equal(pool.calls.length, 0);
});

test('booking and monthly reports scope rows to the caller role', async (t) => {
    const pool = createPool();
    const server = await setup(t, pool);
    const booking = await request(
        server.baseUrl,
        '/api/reports/bookings.pdf',
        server.tokenFor('student', 81)
    );
    const monthly = await request(
        server.baseUrl,
        '/api/reports/bookings/monthly-summary.pdf',
        server.tokenFor('tutor', 73)
    );

    assert.equal(booking.status, 200);
    assert.match(booking.body.toString('latin1'), /SmartTutor - Booking Report/);
    assert.match(pool.calls[0].sql, /b\.student_user_id = \$2/);
    assert.deepEqual(pool.calls[0].values, [0, 81, 250]);

    assert.equal(monthly.status, 200);
    assert.match(
        monthly.body.toString('latin1'),
        /SmartTutor - Monthly Booking Summary/
    );
    assert.match(pool.calls[1].sql, /GROUP BY 1, 2/);
    assert.match(pool.calls[1].sql, /scope_tutor\.user_id = \$1/);
    assert.match(pool.calls[1].sql, /b\.created_at AT TIME ZONE 'UTC'/);
    assert.deepEqual(pool.calls[1].values, [73, null, null, 250]);
});

test('empty reports clearly state that no records were found', async (t) => {
    const pool = createPool({
        async query() { return { rows: [] }; },
    });
    const server = await setup(t, pool);
    const result = await request(
        server.baseUrl,
        '/api/reports/bookings.pdf',
        server.tokenFor('student')
    );

    assert.equal(result.status, 200);
    const text = extractPdfText(result.body);
    assert.match(text, /No records found for this report\./);
    assert.match(text, /Page 1/);
});

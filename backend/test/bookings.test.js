const assert = require('node:assert/strict');
const { test } = require('node:test');
const jwt = require('jsonwebtoken');
const { createBookingHandlers } = require('../bookings');
const { requireAuth } = require('../auth');

const futureDate = new Date(Date.now() + 3 * 86400000).toISOString().slice(0, 10);

function setup({
    tutorOwner = 20,
    currentTutorOwner = tutorOwner,
    booking = { id: 1, student_user_id: 10, status: 'pending', user_id: 20 },
} = {}) {
    const calls = [];
    const notifications = [];
    const insertedRecords = [];
    const pool = {
        async query(sql, values = []) {
            calls.push({ sql, values });
            if (sql.includes('SELECT id, user_id, subject, is_available FROM tutors')) return { rows: [{ id: 7, user_id: tutorOwner, subject: 'Mathematics', is_available: true }] };
            if (sql.includes('SELECT user_id FROM tutors WHERE id = $1')) return { rows: [{ user_id: currentTutorOwner }] };
            if (sql.includes('INSERT INTO bookings')) {
                // Model PostgreSQL's 42P08 for the original uncast $2 in BIGINT
                // and INTEGER contexts so this regression test fails on that query.
                if (!/SELECT \$1, \$2::bigint/.test(sql) || !/WHERE id = \$2::integer/.test(sql)) {
                    const error = new Error('inconsistent types deduced for parameter $2');
                    error.code = '42P08';
                    throw error;
                }
                if (currentTutorOwner == null || Number(currentTutorOwner) !== values[6]) return { rows: [] };
                insertedRecords.push(values);
                return { rows: [{ id: 1 }] };
            }
            if (sql.includes('UPDATE bookings b SET')) {
                if (booking && booking.status === 'pending' && booking.user_id === values[3]) {
                    booking.status = values[0];
                    return { rows: [{ id: 1, student_user_id: booking.student_user_id }] };
                }
                return { rows: [] };
            }
            if (sql.includes('UPDATE bookings SET')) {
                if (booking && booking.status === 'pending' && booking.student_user_id === values[1]) {
                    booking.status = 'cancelled';
                    return { rows: [{ id: 1, tutor_id: 7 }] };
                }
                return { rows: [] };
            }
            if (sql.includes('SELECT b.status, t.user_id')) return { rows: booking ? [{ status: booking.status, user_id: booking.user_id }] : [] };
            if (sql.includes('SELECT student_user_id, status')) return { rows: booking ? [{ student_user_id: booking.student_user_id, status: booking.status }] : [] };
            if (sql.includes('SELECT b.id, b.student_user_id')) return { rows: [{ id: 1, student_user_id: 10, tutor_id: 7, status: booking?.status ?? 'pending' }] };
            if (sql.includes('FROM bookings b JOIN users')) return { rows: [] };
            return { rows: [] };
        },
    };
    const handlers = createBookingHandlers(pool);
    function response() {
        return {
            statusCode: 200,
            status(code) { this.statusCode = code; return this; },
            json(body) { this.body = body; return this; },
        };
    }
    function req({ role = 'student', userId = 10, body = {}, id = '1' } = {}) {
        return {
            auth: { role, sub: String(userId) }, body, params: { id },
            app: { get: () => ({ to(room) { notifications.push(room); return { emit() {} }; } }) },
        };
    }
    return { handlers, calls, notifications, insertedRecords, response, req };
}

test('student can create a booking; student identity comes from JWT', async () => {
    const ctx = setup();
    const res = ctx.response();
    await ctx.handlers.create(ctx.req({ body: { tutor_id: 7, subject: 'Mathematics', requested_date: futureDate, requested_time: '5:00 PM', student_user_id: 999 } }), res);
    assert.equal(res.statusCode, 201);
    const insert = ctx.calls.find((call) => call.sql.includes('INSERT INTO bookings'));
    assert.deepEqual(insert.values, [10, 7, 'Mathematics', futureDate, '5:00 PM', null, 20]);
    assert.match(insert.sql, /SELECT \$1, \$2::bigint/);
    assert.match(insert.sql, /WHERE id = \$2::integer AND user_id = \$7/);
    assert.equal(ctx.insertedRecords.length, 1);
    assert.deepEqual(ctx.notifications, ['user:20']);
});

test('unowned tutor profile is rejected before insert or notification', async () => {
    const ctx = setup({ tutorOwner: null });
    const res = ctx.response();
    await ctx.handlers.create(ctx.req({ body: { tutor_id: 7, subject: 'Mathematics', requested_date: futureDate, requested_time: '5:00 PM' } }), res);
    assert.equal(res.statusCode, 409);
    assert.equal(res.body.code, 'TUTOR_PROFILE_UNOWNED');
    assert.match(res.body.message, /not linked to a tutor account/i);
    assert.equal(ctx.calls.some((call) => call.sql.includes('INSERT INTO bookings')), false);
    assert.equal(ctx.insertedRecords.length, 0);
    assert.deepEqual(ctx.notifications, []);
    assert.equal(ctx.notifications.includes('user:0'), false);
});

test('null and invalid tutor owners all return 409 without records or notifications', async (t) => {
    for (const owner of [null, 0, -1, 'not-an-id']) {
        await t.test(`owner ${String(owner)}`, async () => {
            const ctx = setup({ tutorOwner: owner });
            const res = ctx.response();
            await ctx.handlers.create(ctx.req({ body: {
                tutor_id: 7,
                subject: 'Mathematics',
                requested_date: futureDate,
                requested_time: '5:00 PM',
            } }), res);
            assert.equal(res.statusCode, 409);
            assert.equal(res.body.code, 'TUTOR_PROFILE_UNOWNED');
            assert.equal(ctx.insertedRecords.length, 0);
            assert.deepEqual(ctx.notifications, []);
            assert.equal(ctx.notifications.some((room) => room === 'user:0'), false);
        });
    }
});

test('ownership lost before insert creates no booking and sends no notification', async () => {
    const ctx = setup({ tutorOwner: 20, currentTutorOwner: null });
    const res = ctx.response();
    await ctx.handlers.create(ctx.req({ body: {
        tutor_id: 7,
        subject: 'Mathematics',
        requested_date: futureDate,
        requested_time: '5:00 PM',
    } }), res);
    assert.equal(res.statusCode, 409);
    assert.equal(res.body.code, 'TUTOR_PROFILE_UNOWNED');
    assert.equal(ctx.insertedRecords.length, 0);
    assert.deepEqual(ctx.notifications, []);
});

test('unauthenticated users cannot create bookings', async () => {
    const ctx = setup();
    const res = ctx.response();
    requireAuth({ headers: {} }, res, () => assert.fail('Unauthenticated request passed middleware'));
    assert.equal(res.statusCode, 401);
});

test('self-booking and invalid dates/times are rejected', async () => {
    const self = setup({ tutorOwner: 10 });
    let res = self.response();
    await self.handlers.create(self.req({ body: { tutor_id: 7, requested_date: futureDate, requested_time: '5:00 PM' } }), res);
    assert.equal(res.statusCode, 400);
    const invalid = setup();
    res = invalid.response();
    await invalid.handlers.create(invalid.req({ body: { tutor_id: 7, requested_date: '2025-02-30', requested_time: '25:00' } }), res);
    assert.equal(res.statusCode, 400);
});

test('tutor cannot respond to another tutor booking and invalid transitions are rejected', async () => {
    const otherTutor = setup({ booking: { id: 1, student_user_id: 10, status: 'pending', user_id: 21 } });
    let res = otherTutor.response();
    await otherTutor.handlers.respond(otherTutor.req({ role: 'tutor', userId: 20, body: { status: 'accepted' } }), res);
    assert.equal(res.statusCode, 403);
    const invalid = setup();
    res = invalid.response();
    await invalid.handlers.respond(invalid.req({ role: 'tutor', userId: 20, body: { status: 'cancelled' } }), res);
    assert.equal(res.statusCode, 400);
    const alreadyAnswered = setup({ booking: { id: 1, student_user_id: 10, status: 'accepted', user_id: 20 } });
    res = alreadyAnswered.response();
    await alreadyAnswered.handlers.respond(alreadyAnswered.req({ role: 'tutor', userId: 20, body: { status: 'rejected' } }), res);
    assert.equal(res.statusCode, 409);
});

test('student cannot respond and non-student cannot cancel a booking', async () => {
    const studentResponse = setup();
    let res = studentResponse.response();
    await studentResponse.handlers.respond(studentResponse.req({
        role: 'student',
        userId: 10,
        body: { status: 'accepted' },
    }), res);
    assert.equal(res.statusCode, 403);
    assert.equal(studentResponse.calls.length, 0);

    const tutorCancel = setup();
    res = tutorCancel.response();
    await tutorCancel.handlers.cancel(tutorCancel.req({ role: 'tutor', userId: 20 }), res);
    assert.equal(res.statusCode, 403);
    assert.equal(tutorCancel.calls.length, 0);
});

test('owning tutor can accept a pending booking and student can cancel a pending request', async () => {
    const tutor = setup();
    let res = tutor.response();
    await tutor.handlers.respond(tutor.req({ role: 'tutor', userId: 20, body: { status: 'accepted' } }), res);
    assert.equal(res.statusCode, 200);
    assert.equal(res.body.booking.status, 'accepted');
    assert.deepEqual(tutor.calls.find((call) => call.sql.includes('UPDATE bookings b SET')).values, ['accepted', null, 1, 20]);

    const student = setup();
    res = student.response();
    await student.handlers.cancel(student.req(), res);
    assert.equal(res.statusCode, 200);
    assert.equal(res.body.booking.status, 'cancelled');
    assert.match(student.calls.find((call) => call.sql.includes("SET status = 'cancelled'")).sql, /status = 'pending'/);
});

test('owning tutor can reject a pending booking', async () => {
    const tutor = setup();
    const res = tutor.response();
    await tutor.handlers.respond(tutor.req({
        role: 'tutor',
        userId: 20,
        body: { status: 'rejected', tutor_response: 'Unavailable at that time.' },
    }), res);
    assert.equal(res.statusCode, 200);
    assert.equal(res.body.booking.status, 'rejected');
    assert.deepEqual(tutor.calls.find((call) => call.sql.includes('UPDATE bookings b SET')).values, [
        'rejected', 'Unavailable at that time.', 1, 20,
    ]);
});

test('student cannot cancel another student booking', async () => {
    const ctx = setup({ booking: { id: 1, student_user_id: 11, status: 'pending', user_id: 20 } });
    const res = ctx.response();
    await ctx.handlers.cancel(ctx.req({ userId: 10 }), res);
    assert.equal(res.statusCode, 403);
});

test('students and tutors list bookings through their own ownership predicates', async () => {
    const student = setup();
    let res = student.response();
    await student.handlers.list(student.req(), res);
    assert.match(student.calls[0].sql, /WHERE b\.student_user_id = \$1/);
    assert.deepEqual(student.calls[0].values, [10]);
    const tutor = setup();
    res = tutor.response();
    await tutor.handlers.list(tutor.req({ role: 'tutor', userId: 20 }), res);
    assert.match(tutor.calls[0].sql, /WHERE t\.user_id = \$1/);
    assert.deepEqual(tutor.calls[0].values, [20]);

    const unsupported = setup();
    res = unsupported.response();
    await unsupported.handlers.list(unsupported.req({ role: 'admin', userId: 99 }), res);
    assert.equal(res.statusCode, 403);
    assert.equal(unsupported.calls.length, 0);
});

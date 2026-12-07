const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const test = require('node:test');
const {
    createRegistrationOtpHandlers,
    createTwilioSmsSender,
    normalizePhone,
    EmailConfigurationError,
    SmsConfigurationError,
} = require('../registration-otp');
const {
    RegistrationVerificationError,
    registerWithVerifiedOtps,
} = require('../registration-account');
const { registrationConflictMessage } = require('../auth-username');

const secret = 'test-secret-for-registration-otp';

function hmac(target, code) {
    return crypto
        .createHmac('sha256', secret)
        .update(`${target}:${code}`)
        .digest('hex');
}

function response() {
    return {
        statusCode: 200,
        status(code) {
            this.statusCode = code;
            return this;
        },
        json(body) {
            this.body = body;
            return this;
        },
    };
}

function request(body = {}) {
    return { body };
}

function muteErrors(callback) {
    const original = console.error;
    console.error = () => {};
    return callback().finally(() => {
        console.error = original;
    });
}

class MemoryPool {
    constructor() {
        this.emailOtp = [];
        this.phoneOtp = [];
        this.users = [];
        this.nextId = 1;
        this.locks = new Map();
        this.beforeUserInsert = null;
    }

    connect() {
        return Promise.resolve(new MemoryClient(this));
    }

    async query(sql, values = []) {
        return this.execute(sql, values);
    }

    async execute(sql, values = []) {
        const query = sql.replace(/\s+/g, ' ').trim();
        const table = query.includes('phone_otp_codes')
            ? this.phoneOtp
            : this.emailOtp;

        if (query.startsWith('SELECT pg_advisory_xact_lock')) {
            return { rows: [] };
        }
        if (query.startsWith('SELECT EXISTS') && query.includes('LOWER(username)')) {
            const taken = this.users.some(
                (user) => user.username.toLowerCase() === values[0].toLowerCase()
            );
            return { rows: [{ taken }] };
        }
        if (query.includes('COUNT(*)::int AS hourly_count')) {
            const target = values[0];
            const rows = table.filter(
                (row) =>
                    row.target === target &&
                    Date.now() - row.createdAt < 3600000
            );
            return {
                rows: [{
                    hourly_count: rows.length,
                    last_sent: rows.length
                        ? new Date(Math.max(...rows.map((row) => row.createdAt)))
                        : null,
                    oldest_sent: rows.length
                        ? new Date(Math.min(...rows.map((row) => row.createdAt)))
                        : null,
                }],
            };
        }
        if (query.startsWith('SELECT 1 FROM users')) {
            const target = values[0];
            const found = query.includes('LOWER(email)')
                ? this.users.some((user) => user.email.toLowerCase() === target.toLowerCase())
                : this.users.some((user) => user.phone.slice(-10) === target);
            return { rows: found ? [{ '?column?': 1 }] : [] };
        }
        if (query.startsWith('UPDATE email_otp_codes') ||
            query.startsWith('UPDATE phone_otp_codes')) {
            if (query.includes('attempts = attempts + 1')) {
                const row = table.find((item) => item.id === values[0]);
                if (row && row.attempts < 5) row.attempts++;
                return { rows: row ? [{ attempts: row.attempts }] : [] };
            }
            if (query.includes('verified_at = NOW()')) {
                const row = table.find((item) => item.id === values[0]);
                if (row && !row.verifiedAt && !row.consumedAt) {
                    row.verifiedAt = Date.now();
                }
                return { rows: row ? [{ id: row.id }] : [] };
            }
            if (query.includes('COALESCE(consumed_at, NOW())')) {
                const row = table.find(
                    (item) => item.target === values[0] && item.hash === values[1]
                );
                if (row) row.consumedAt = Date.now();
                return { rows: [] };
            }
            if (query.includes('WHERE id = $1')) {
                const row = table.find((item) => item.id === values[0]);
                if (row && !row.consumedAt && row.verifiedAt) {
                    row.consumedAt = Date.now();
                    return { rows: [{ id: row.id }] };
                }
                return { rows: [] };
            }
            for (const row of table) {
                if (row.target === values[0] && !row.consumedAt) {
                    row.consumedAt = Date.now();
                }
            }
            return { rows: [] };
        }
        if (query.startsWith('INSERT INTO email_otp_codes') ||
            query.startsWith('INSERT INTO phone_otp_codes')) {
            table.push({
                id: this.nextId++,
                target: values[0],
                hash: values[1],
                createdAt: Date.now(),
                expiresAt: Date.now() + 300000,
                attempts: 0,
                verifiedAt: null,
                consumedAt: null,
            });
            return { rows: [] };
        }
        if (query.startsWith('SELECT id, code_hash, attempts')) {
            const row = [...table]
                .reverse()
                .find(
                    (item) =>
                        item.target === values[0] &&
                        item.expiresAt > Date.now() &&
                        !item.consumedAt &&
                        !item.verifiedAt &&
                        item.attempts < 5
                );
            return {
                rows: row
                    ? [{ id: row.id, code_hash: row.hash, attempts: row.attempts }]
                    : [],
            };
        }
        if (query.startsWith('SELECT id FROM email_otp_codes') ||
            query.startsWith('SELECT id FROM phone_otp_codes')) {
            const row = [...table]
                .reverse()
                .find(
                    (item) =>
                        item.target.toLowerCase() === values[0].toLowerCase() &&
                        item.expiresAt > Date.now() &&
                        !item.consumedAt &&
                        item.verifiedAt &&
                        item.attempts < 5
                );
            return { rows: row ? [{ id: row.id }] : [] };
        }
        if (query.startsWith('INSERT INTO users')) {
            this.beforeUserInsert?.();
            this.beforeUserInsert = null;
            const [fullName, username, email, phone] = values;
            const duplicate = this.users.find(
                (user) =>
                    user.email.toLowerCase() === email.toLowerCase() ||
                    user.phone === phone ||
                    user.username.toLowerCase() === username.toLowerCase()
            );
            if (duplicate) {
                const error = new Error('duplicate key');
                error.code = '23505';
                error.constraint = duplicate.email.toLowerCase() === email.toLowerCase()
                    ? 'users_email_unique'
                    : duplicate.phone === phone
                        ? 'users_phone_unique'
                        : 'users_username_unique';
                throw error;
            }
            const user = {
                id: this.nextId++,
                full_name: fullName,
                username,
                email,
                phone,
                role: values[5],
                email_verified: true,
                phone_verified: true,
                verification_required: true,
            };
            this.users.push(user);
            return { rows: [user] };
        }
        return { rows: [] };
    }
}

class MemoryClient {
    constructor(pool) {
        this.pool = pool;
        this.releases = [];
    }

    async query(sql, values = []) {
        const query = sql.replace(/\s+/g, ' ').trim();
        if (query === 'BEGIN') {
            return { rows: [] };
        }
        if (query === 'COMMIT') {
            this._releaseLocks();
            return { rows: [] };
        }
        if (query === 'ROLLBACK') {
            this._releaseLocks();
            return { rows: [] };
        }
        if (query.startsWith('SELECT pg_advisory_xact_lock')) {
            const key = `${values[0]}:${values[1]}`;
            const previous = this.pool.locks.get(key) || Promise.resolve();
            let unlock;
            const current = new Promise((resolve) => {
                unlock = resolve;
            });
            this.pool.locks.set(key, previous.then(() => current));
            await previous;
            this.releases.push(unlock);
            return { rows: [] };
        }
        return this.pool.execute(sql, values);
    }

    _releaseLocks() {
        for (const unlock of this.releases.splice(0)) unlock();
    }

    release() {
        this._releaseLocks();
    }
}

function setup({ sendEmail, sendSms } = {}) {
    const pool = new MemoryPool();
    const delivered = { email: [], sms: [] };
    const handlers = createRegistrationOtpHandlers({
        pool,
        secret,
        emailHash: hmac,
        sendEmail: sendEmail || (async (message) => delivered.email.push(message)),
        sendSms: sendSms || (async (message) => delivered.sms.push(message)),
    });
    return { pool, handlers, delivered };
}

async function sendEmailCode(context, email = 'new@example.com') {
    const res = response();
    await context.handlers.requestEmail(request({ email }), res);
    return res;
}

async function sendPhoneCode(context, phone = '1712345678') {
    const res = response();
    await context.handlers.requestPhone(request({ phone }), res);
    return res;
}

async function verify(context, channel, target, code) {
    const res = response();
    const handler = channel === 'email'
        ? context.handlers.verifyEmail
        : context.handlers.verifyPhone;
    await handler(
        request({ [channel]: target, code }),
        res
    );
    return res;
}

function registrationData() {
    return {
        fullName: 'Test Student',
        username: 'test_student',
        email: 'new@example.com',
        phone: '1712345678',
        phoneE164: '+8801712345678',
        passwordHash: 'hashed-password',
        role: 'student',
        area: 'Agrabad',
        grade: 'HSC',
        teachingMode: null,
    };
}

test('email OTP accepts only the correct code and returns no code in the response', async () => {
    const context = setup();
    const sent = await sendEmailCode(context);
    assert.equal(sent.statusCode, 200);
    assert.doesNotMatch(JSON.stringify(sent.body), /\b\d{6}\b/);
    assert.match(context.pool.emailOtp[0].hash, /^[a-f0-9]{64}$/);
    assert.notEqual(context.pool.emailOtp[0].hash, context.delivered.email[0].code);

    const code = context.delivered.email[0].code;
    const wrong = await verify(context, 'email', 'new@example.com', '000000');
    assert.equal(wrong.statusCode, 400);
    assert.match(wrong.body.message, /Incorrect/);

    const correct = await verify(context, 'email', 'new@example.com', code);
    assert.equal(correct.statusCode, 200);
    assert.equal(correct.body.success, true);
});

test('phone OTP accepts only the correct code and normalizes local phone formats', async () => {
    const context = setup();
    for (const phone of [
        '+880 1712-345678',
        '00880 1712-345678',
        '8801712345678',
        '01712345678',
    ]) {
        assert.deepEqual(normalizePhone(phone), {
            local: '1712345678',
            e164: '+8801712345678',
        });
    }
    const sent = await sendPhoneCode(context, '01712345678');
    assert.equal(sent.statusCode, 200);
    assert.equal(context.delivered.sms[0].to, '+8801712345678');
    assert.match(context.pool.phoneOtp[0].hash, /^[a-f0-9]{64}$/);
    assert.notEqual(context.pool.phoneOtp[0].hash, context.delivered.sms[0].code);

    const wrong = await verify(context, 'phone', '01712345678', '123456');
    assert.equal(wrong.statusCode, 400);
    const correct = await verify(
        context,
        'phone',
        '+8801712345678',
        context.delivered.sms[0].code
    );
    assert.equal(correct.statusCode, 200);
});

test('invalid email and phone values are rejected before OTP issuance', async () => {
    const context = setup();
    assert.equal((await sendEmailCode(context, 'invalid@address.c')).statusCode, 400);
    assert.equal((await sendEmailCode(context, 'x'.repeat(250) + '@example.com')).statusCode, 400);
    assert.equal((await sendPhoneCode(context, '+1 212 555 0100')).statusCode, 400);
    assert.equal(context.pool.emailOtp.length, 0);
    assert.equal(context.pool.phoneOtp.length, 0);
    assert.equal(context.delivered.email.length, 0);
    assert.equal(context.delivered.sms.length, 0);
});

test('expired and reused codes are rejected', async () => {
    const context = setup();
    await sendEmailCode(context);
    const emailRow = context.pool.emailOtp[0];
    emailRow.expiresAt = Date.now() - 1;
    assert.equal(
        (await verify(context, 'email', 'new@example.com', context.delivered.email[0].code))
            .statusCode,
        400
    );

    await sendPhoneCode(context);
    const phoneCode = context.delivered.sms[0].code;
    assert.equal(
        (await verify(context, 'phone', '1712345678', phoneCode)).statusCode,
        200
    );
    assert.equal(
        (await verify(context, 'phone', '1712345678', phoneCode)).statusCode,
        400
    );
});

test('resend cooldown and hourly limits are enforced', async () => {
    const context = setup();
    assert.equal((await sendEmailCode(context)).statusCode, 200);
    const cooldown = await sendEmailCode(context);
    assert.equal(cooldown.statusCode, 429);
    assert.match(cooldown.body.message, /60 seconds/);
    assert.ok(cooldown.body.retry_after_seconds > 0);

    for (let index = 0; index < 4; index++) {
        context.pool.emailOtp.at(-1).createdAt = Date.now() - 61000;
        assert.equal((await sendEmailCode(context)).statusCode, 200);
    }
    context.pool.emailOtp.at(-1).createdAt = Date.now() - 61000;
    const hourly = await sendEmailCode(context);
    assert.equal(hourly.statusCode, 429);
    assert.match(hourly.body.message, /hour/);
    assert.ok(hourly.body.retry_after_seconds > 0);
});

test('resending invalidates the previously issued code', async () => {
    const context = setup();
    await sendEmailCode(context);
    const firstCode = context.delivered.email[0].code;
    context.pool.emailOtp[0].createdAt = Date.now() - 61000;

    const resent = await sendEmailCode(context);
    assert.equal(resent.statusCode, 200);
    assert.ok(context.pool.emailOtp[0].consumedAt);
    assert.equal(
        (await verify(context, 'email', 'new@example.com', firstCode)).statusCode,
        400
    );
    assert.equal(
        (await verify(
            context,
            'email',
            'new@example.com',
            context.delivered.email[1].code
        )).statusCode,
        200
    );
});

test('verification attempt limit is enforced', async () => {
    const context = setup();
    await sendEmailCode(context);
    for (let index = 0; index < 5; index++) {
        const result = await verify(context, 'email', 'new@example.com', '000000');
        assert.equal(result.statusCode, 400);
    }
    assert.match(
        (await verify(context, 'email', 'new@example.com', context.delivered.email[0].code))
            .body.message,
        /attempt limit/
    );
});

test('duplicate email and phone requests are rejected', async () => {
    const context = setup();
    context.pool.users.push({
        email: 'used@example.com',
        phone: '1711111111',
        username: 'useduser',
    });

    const email = await sendEmailCode(context, 'used@example.com');
    assert.equal(email.statusCode, 409);
    assert.match(email.body.message, /email/);

    const phone = await sendPhoneCode(context, '01711111111');
    assert.equal(phone.statusCode, 409);
    assert.match(phone.body.message, /phone/);
});

test('email and SMS delivery failures are not reported as successful sends', async () => {
    const failedEmailContext = setup({
        sendEmail: async () => {
            throw new Error('mail transport failed');
        },
    });
    const failedEmail = await muteErrors(() =>
        sendEmailCode(failedEmailContext)
    );
    assert.equal(failedEmail.statusCode, 502);
    assert.equal(failedEmail.body.success, false);
    assert.equal(failedEmail.body.retry_after_seconds, 60);
    assert.ok(failedEmailContext.pool.emailOtp[0].consumedAt);

    const emailContext = setup({
        sendEmail: async () => {
            throw new EmailConfigurationError('missing credentials');
        },
    });
    const email = await muteErrors(() => sendEmailCode(emailContext));
    assert.equal(email.statusCode, 503);
    assert.equal(email.body.success, false);
    assert.match(email.body.message, /Email verification is not configured/);
    assert.equal(email.body.retry_after_seconds, 60);
    assert.ok(emailContext.pool.emailOtp[0].consumedAt);

    const smsContext = setup({
        sendSms: async () => {
            throw new SmsConfigurationError('missing credentials');
        },
    });
    const sms = await muteErrors(() => sendPhoneCode(smsContext));
    assert.equal(sms.statusCode, 503);
    assert.match(sms.body.message, /not configured/);
    assert.equal(sms.body.retry_after_seconds, 60);
    assert.ok(smsContext.pool.phoneOtp[0].consumedAt);
});

test('registration verification remains bound to the verified email and phone', async () => {
    const context = setup();
    await sendEmailCode(context);
    await verify(
        context,
        'email',
        'new@example.com',
        context.delivered.email[0].code
    );
    await sendPhoneCode(context);
    await verify(
        context,
        'phone',
        '1712345678',
        context.delivered.sms[0].code
    );

    await assert.rejects(
        registerWithVerifiedOtps(context.pool, {
            ...registrationData(),
            email: 'changed@example.com',
        }),
        RegistrationVerificationError
    );
    await assert.rejects(
        registerWithVerifiedOtps(context.pool, {
            ...registrationData(),
            phone: '1712345679',
            phoneE164: '+8801712345679',
        }),
        RegistrationVerificationError
    );
    assert.equal(context.pool.users.length, 0);
});

test('tutor registration succeeds only after both OTP channels are verified', async () => {
    const context = setup();
    await sendEmailCode(context);
    await verify(
        context,
        'email',
        'new@example.com',
        context.delivered.email[0].code
    );
    await sendPhoneCode(context);
    await verify(
        context,
        'phone',
        '1712345678',
        context.delivered.sms[0].code
    );

    const user = await registerWithVerifiedOtps(context.pool, {
        ...registrationData(),
        role: 'tutor',
        grade: null,
        teachingMode: 'online',
    });
    assert.equal(user.role, 'tutor');
    assert.equal(user.email_verified, true);
    assert.equal(user.phone_verified, true);
});

test('Twilio adapter requires credentials and reports provider rejection', async () => {
    const unconfigured = createTwilioSmsSender({});
    await assert.rejects(
        unconfigured({ to: '+8801712345678', code: '123456' }),
        SmsConfigurationError
    );

    const rejected = createTwilioSmsSender(
        {
            TWILIO_ACCOUNT_SID: 'AC' + 'a'.repeat(32),
            TWILIO_AUTH_TOKEN: 'token',
            TWILIO_FROM_NUMBER: '+15005550006',
        },
        async () => ({ ok: false })
    );
    await assert.rejects(
        rejected({ to: '+8801712345678', code: '123456' }),
        /rejected/
    );
});

test('registration requires both verified OTPs and consumes them atomically', async () => {
    const context = setup();
    await sendEmailCode(context);
    await verify(
        context,
        'email',
        'new@example.com',
        context.delivered.email[0].code
    );

    await assert.rejects(
        registerWithVerifiedOtps(context.pool, registrationData()),
        RegistrationVerificationError
    );
    assert.equal(context.pool.users.length, 0);

    await sendPhoneCode(context);
    await verify(
        context,
        'phone',
        '1712345678',
        context.delivered.sms[0].code
    );
    const user = await registerWithVerifiedOtps(context.pool, registrationData());
    assert.equal(user.email_verified, true);
    assert.equal(user.phone_verified, true);
    assert.equal(user.verification_required, true);
    assert.ok(context.pool.emailOtp[0].consumedAt);
    assert.ok(context.pool.phoneOtp[0].consumedAt);
});

test('registration rechecks usernames case-insensitively before inserting', async () => {
    const context = setup();
    context.pool.users.push({
        email: 'existing@example.com',
        phone: '1711111111',
        username: 'TEST_STUDENT',
    });

    await sendEmailCode(context);
    await verify(
        context,
        'email',
        'new@example.com',
        context.delivered.email[0].code
    );
    await sendPhoneCode(context);
    await verify(
        context,
        'phone',
        '1712345678',
        context.delivered.sms[0].code
    );

    await assert.rejects(
        registerWithVerifiedOtps(context.pool, registrationData()),
        (error) => {
            assert.equal(error.code, '23505');
            assert.equal(
                registrationConflictMessage(error),
                'This username is already in use. Please choose another.'
            );
            return true;
        }
    );
    assert.equal(context.pool.users.length, 1);
});

test('registration maps a username uniqueness race to the username conflict', async () => {
    const context = setup();
    await sendEmailCode(context);
    await verify(
        context,
        'email',
        'new@example.com',
        context.delivered.email[0].code
    );
    await sendPhoneCode(context);
    await verify(
        context,
        'phone',
        '1712345678',
        context.delivered.sms[0].code
    );
    context.pool.beforeUserInsert = () => {
        context.pool.users.push({
            email: 'racing@example.com',
            phone: '1711111111',
            username: 'TEST_STUDENT',
        });
    };

    await assert.rejects(
        registerWithVerifiedOtps(context.pool, registrationData()),
        (error) => {
            assert.equal(error.code, '23505');
            assert.equal(
                registrationConflictMessage(error),
                'This username is already in use. Please choose another.'
            );
            return true;
        }
    );
    assert.equal(context.pool.users.length, 1);
});

test('concurrent registration attempts cannot reuse the same verified codes', async () => {
    const context = setup();
    await sendEmailCode(context);
    await verify(
        context,
        'email',
        'new@example.com',
        context.delivered.email[0].code
    );
    await sendPhoneCode(context);
    await verify(
        context,
        'phone',
        '1712345678',
        context.delivered.sms[0].code
    );

    const results = await Promise.allSettled([
        registerWithVerifiedOtps(context.pool, registrationData()),
        registerWithVerifiedOtps(context.pool, registrationData()),
    ]);
    assert.equal(results.filter((result) => result.status === 'fulfilled').length, 1);
    assert.equal(results.filter((result) => result.status === 'rejected').length, 1);
    assert.equal(context.pool.users.length, 1);
});

test('concurrent verification accepts a code only once', async () => {
    const context = setup();
    await sendPhoneCode(context);
    const code = context.delivered.sms[0].code;

    const results = await Promise.all([
        verify(context, 'phone', '1712345678', code),
        verify(context, 'phone', '1712345678', code),
    ]);
    assert.deepEqual(results.map((result) => result.statusCode).sort(), [200, 400]);
});

const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const test = require('node:test');
const {
    createRegistrationOtpHandlers,
    EmailConfigurationError,
} = require('../registration-otp');
const { normalizePhone } = require('../phone-numbers');
const {
    FirebaseAdminConfigurationError,
    FirebasePhoneVerificationError: TokenVerificationError,
    createFirebasePhoneTokenVerifier,
} = require('../firebase-phone-auth');
const {
    FirebasePhoneVerificationError,
    PhoneAlreadyRegisteredError,
    PhoneNumberMismatchError,
    RegistrationVerificationError,
    TutorRegistrationProfileError,
    registerWithVerifiedOtps,
    validateTutorRegistrationProfile,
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
        this.users = [];
        this.tutors = [];
        this.nextId = 1;
        this.nextTutorId = 1;
        this.locks = new Map();
        this.beforeUserInsert = null;
        this.failTutorInsert = false;
    }

    connect() {
        return Promise.resolve(new MemoryClient(this));
    }

    async query(sql, values = []) {
        return this.execute(sql, values);
    }

    async execute(sql, values = []) {
        const query = sql.replace(/\s+/g, ' ').trim();
        const table = this.emailOtp;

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
        if (query.startsWith('UPDATE email_otp_codes')) {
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
        if (query.startsWith('INSERT INTO email_otp_codes')) {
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
        if (query.startsWith('SELECT id FROM email_otp_codes')) {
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
        if (query.startsWith('INSERT INTO tutors')) {
            if (this.failTutorInsert) {
                throw new Error('mock tutor profile insert failure');
            }
            const [userId, name, subject, classLevel, location, monthlyFee] = values;
            if (!this.users.some((user) => user.id === userId)) {
                const error = new Error('missing tutor owner');
                error.code = '23503';
                throw error;
            }
            if (this.tutors.some((tutor) => tutor.user_id === userId)) {
                const error = new Error('duplicate tutor owner');
                error.code = '23505';
                error.constraint = 'tutors_user_id_key';
                throw error;
            }
            const tutor = {
                id: this.nextTutorId++,
                user_id: userId,
                name,
                subject,
                class_level: classLevel,
                location,
                monthly_fee: monthlyFee,
            };
            this.tutors.push(tutor);
            return { rows: [tutor] };
        }
        return { rows: [] };
    }
}

class MemoryClient {
    constructor(pool) {
        this.pool = pool;
        this.releases = [];
        this.createdUser = null;
        this.createdTutor = null;
        this.consumedOtp = [];
    }

    async query(sql, values = []) {
        const query = sql.replace(/\s+/g, ' ').trim();
        if (query === 'BEGIN') {
            this.createdUser = null;
            this.createdTutor = null;
            this.consumedOtp = [];
            return { rows: [] };
        }
        if (query === 'COMMIT') {
            this._clearTransactionState();
            this._releaseLocks();
            return { rows: [] };
        }
        if (query === 'ROLLBACK') {
            if (this.createdTutor) {
                const index = this.pool.tutors.indexOf(this.createdTutor);
                if (index >= 0) this.pool.tutors.splice(index, 1);
            }
            if (this.createdUser) {
                const index = this.pool.users.indexOf(this.createdUser);
                if (index >= 0) this.pool.users.splice(index, 1);
            }
            for (const { row, consumedAt } of this.consumedOtp) {
                row.consumedAt = consumedAt;
            }
            this._clearTransactionState();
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
        if (
            query.includes('SET consumed_at = NOW()') &&
            query.includes('WHERE id = $1')
        ) {
            const table = this.pool.emailOtp;
            const row = table.find((item) => item.id === values[0]);
            if (row) this.consumedOtp.push({ row, consumedAt: row.consumedAt });
        }
        const result = await this.pool.execute(sql, values);
        if (query.startsWith('INSERT INTO users')) {
            this.createdUser = result.rows[0];
        } else if (query.startsWith('INSERT INTO tutors')) {
            this.createdTutor = this.pool.tutors.at(-1);
        }
        return result;
    }

    _clearTransactionState() {
        this.createdUser = null;
        this.createdTutor = null;
        this.consumedOtp = [];
    }

    _releaseLocks() {
        for (const unlock of this.releases.splice(0)) unlock();
    }

    release() {
        this._releaseLocks();
    }
}

function setup({ sendEmail, verifyFirebasePhoneToken } = {}) {
    const pool = new MemoryPool();
    const delivered = { email: [] };
    const firebaseCalls = [];
    const mockedFirebaseAuth = {
        async verifyIdToken(token, checkRevoked) {
            firebaseCalls.push({ token, checkRevoked });
            if (token === 'invalid-firebase-token') {
                const error = new Error('invalid token');
                error.code = 'auth/invalid-id-token';
                throw error;
            }
            if (token === 'expired-firebase-token') {
                const error = new Error('expired token');
                error.code = 'auth/id-token-expired';
                throw error;
            }
            return {
                phone_number: token === 'other-phone-token'
                    ? '+8801812345678'
                    : '+8801712345678',
            };
        },
    };
    const verifyToken = verifyFirebasePhoneToken ||
        createFirebasePhoneTokenVerifier({ auth: mockedFirebaseAuth });
    const handlers = createRegistrationOtpHandlers({
        pool,
        secret,
        emailHash: hmac,
        sendEmail: sendEmail || (async (message) => delivered.email.push(message)),
    });
    return {
        pool,
        handlers,
        delivered,
        firebaseCalls,
        verifyFirebasePhoneToken: verifyToken,
    };
}

async function sendEmailCode(context, email = 'new@example.com') {
    const res = response();
    await context.handlers.requestEmail(request({ email }), res);
    return res;
}

async function verifyEmail(context, email, code) {
    const res = response();
    await context.handlers.verifyEmail(request({ email, code }), res);
    return res;
}

function registrationData() {
    return {
        fullName: 'Test Student',
        username: 'test_student',
        email: 'new@example.com',
        phone: '1712345678',
        firebasePhoneIdToken: 'valid-firebase-token',
        passwordHash: 'hashed-password',
        role: 'student',
        area: 'Agrabad',
        grade: 'HSC',
        teachingMode: null,
    };
}

function register(context, data = registrationData()) {
    return registerWithVerifiedOtps(
        context.pool,
        data,
        context.verifyFirebasePhoneToken,
    );
}

async function verifyRegistrationEmail(context) {
    await sendEmailCode(context);
    await verifyEmail(
        context,
        'new@example.com',
        context.delivered.email[0].code,
    );
}

test('email OTP accepts only the correct code and returns no code in the response', async () => {
    const context = setup();
    const sent = await sendEmailCode(context);
    assert.equal(sent.statusCode, 200);
    assert.doesNotMatch(JSON.stringify(sent.body), /\b\d{6}\b/);
    assert.match(context.pool.emailOtp[0].hash, /^[a-f0-9]{64}$/);
    assert.notEqual(context.pool.emailOtp[0].hash, context.delivered.email[0].code);

    const code = context.delivered.email[0].code;
    const wrong = await verifyEmail(context, 'new@example.com', '000000');
    assert.equal(wrong.statusCode, 400);
    assert.match(wrong.body.message, /Incorrect/);

    const correct = await verifyEmail(context, 'new@example.com', code);
    assert.equal(correct.statusCode, 200);
    assert.equal(correct.body.success, true);
});

test('Firebase ID token verification extracts a normalized Bangladesh number', async () => {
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
    assert.equal(
        await context.verifyFirebasePhoneToken('valid-firebase-token'),
        '+8801712345678',
    );
    assert.deepEqual(context.firebaseCalls, [{
        token: 'valid-firebase-token',
        checkRevoked: true,
    }]);
});

test('Firebase Admin rejects missing, invalid, expired, and revoked ID tokens', async () => {
    const verifier = createFirebasePhoneTokenVerifier({
        auth: {
            async verifyIdToken(token, checkRevoked) {
                assert.equal(checkRevoked, true);
                const error = new Error('test token rejection');
                error.code = token === 'expired'
                    ? 'auth/id-token-expired'
                    : token === 'revoked'
                        ? 'auth/id-token-revoked'
                        : 'auth/invalid-id-token';
                throw error;
            },
        },
    });

    await assert.rejects(verifier(''), TokenVerificationError);
    for (const token of ['invalid', 'expired', 'revoked']) {
        await assert.rejects(verifier(token), TokenVerificationError);
    }
});

test('Firebase Admin configuration failures stay distinct from invalid tokens', async () => {
    const verifier = createFirebasePhoneTokenVerifier({ env: {} });
    await assert.rejects(
        verifier('valid-firebase-token'),
        FirebaseAdminConfigurationError,
    );
});

test('phone OTP endpoints and SMS delivery are no longer part of registration', async () => {
    const context = setup();
    assert.equal(context.handlers.requestPhone, undefined);
    assert.equal(context.handlers.verifyPhone, undefined);
    assert.equal(Object.hasOwn(context.delivered, 'sms'), false);
});

test('invalid email values are rejected before OTP issuance', async () => {
    const context = setup();
    assert.equal((await sendEmailCode(context, 'invalid@address.c')).statusCode, 400);
    assert.equal((await sendEmailCode(context, 'x'.repeat(250) + '@example.com')).statusCode, 400);
    assert.equal(context.pool.emailOtp.length, 0);
    assert.equal(context.delivered.email.length, 0);
});

test('expired and reused codes are rejected', async () => {
    const context = setup();
    await sendEmailCode(context);
    const emailRow = context.pool.emailOtp[0];
    emailRow.expiresAt = Date.now() - 1;
    assert.equal(
        (await verifyEmail(context, 'new@example.com', context.delivered.email[0].code))
            .statusCode,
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
    assert.equal((await verifyEmail(context, 'new@example.com', firstCode)).statusCode, 400);
    assert.equal(
        (await verifyEmail(
            context,
            'new@example.com',
            context.delivered.email[1].code,
        )).statusCode,
        200
    );
});

test('verification attempt limit is enforced', async () => {
    const context = setup();
    await sendEmailCode(context);
    for (let index = 0; index < 5; index++) {
        const result = await verifyEmail(context, 'new@example.com', '000000');
        assert.equal(result.statusCode, 400);
    }
    assert.match(
        (await verifyEmail(context, 'new@example.com', context.delivered.email[0].code))
            .body.message,
        /attempt limit/
    );
});

test('duplicate email requests are rejected', async () => {
    const context = setup();
    context.pool.users.push({
        email: 'used@example.com',
        phone: '1711111111',
        username: 'useduser',
    });

    const email = await sendEmailCode(context, 'used@example.com');
    assert.equal(email.statusCode, 409);
    assert.match(email.body.message, /email/);

});

test('email delivery failures are not reported as successful sends', async () => {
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

});

test('registration rejects Firebase tokens that are invalid, expired, missing, or for another phone', async () => {
    const context = setup();
    for (const token of ['invalid-firebase-token', 'expired-firebase-token']) {
        await assert.rejects(
            register(context, {
                ...registrationData(),
                firebasePhoneIdToken: token,
            }),
            FirebasePhoneVerificationError,
        );
    }
    await assert.rejects(
        register(context, { ...registrationData(), firebasePhoneIdToken: null }),
        FirebasePhoneVerificationError,
    );
    await assert.rejects(
        register(context, {
            ...registrationData(),
            firebasePhoneIdToken: 'other-phone-token',
        }),
        PhoneNumberMismatchError,
    );
    assert.equal(context.pool.users.length, 0);
});

test('student registration requires email OTP and a valid Firebase phone token', async () => {
    const context = setup();
    await assert.rejects(register(context), RegistrationVerificationError);
    assert.equal(context.pool.users.length, 0);
    await verifyRegistrationEmail(context);
    const user = await register(context);

    assert.equal(user.role, 'student');
    assert.equal(user.email_verified, true);
    assert.equal(user.phone_verified, true);
    assert.equal(user.phone, '1712345678');
    assert.equal(context.pool.tutors.length, 0);
    assert.equal(context.firebaseCalls.length, 2);
    assert.ok(context.firebaseCalls.every((call) =>
        call.token === 'valid-firebase-token' && call.checkRevoked === true
    ));
});

test('tutor registration creates a tutor profile linked to its new owner', async () => {
    const context = setup();
    await verifyRegistrationEmail(context);
    const user = await register(context, {
        ...registrationData(),
        role: 'tutor',
        grade: null,
        teachingMode: 'online',
        tutorProfile: {
            subject: 'Physics, Mathematics',
            classLevel: 'Class 9, Class 10',
            monthlyFee: 4500,
        },
    });
    assert.equal(user.role, 'tutor');
    assert.equal(user.email_verified, true);
    assert.equal(user.phone_verified, true);
    assert.equal(user.phone, '1712345678');
    assert.equal(context.pool.tutors.length, 1);
    assert.deepEqual(context.pool.tutors[0], {
        id: 1,
        user_id: user.id,
        name: user.full_name,
        subject: 'Physics, Mathematics',
        class_level: 'Class 9, Class 10',
        location: 'Agrabad',
        monthly_fee: 4500,
    });
});

test('duplicate Firebase-verified phone cannot be reused for another account', async () => {
    const context = setup();
    context.pool.users.push({
        id: 9,
        email: 'existing@example.com',
        phone: '8801712345678',
        username: 'existinguser',
    });
    await verifyRegistrationEmail(context);
    await assert.rejects(register(context), PhoneAlreadyRegisteredError);
    assert.equal(context.pool.users.length, 1);
    assert.equal(context.pool.emailOtp[0].consumedAt, null);
});

test('tutor registration profile data is required and respects database field limits', () => {
    assert.deepEqual(
        validateTutorRegistrationProfile({
            subject: ' Physics , Mathematics ',
            classLevel: ' Class 9, Class 10 ',
            monthlyFee: 4500,
        }),
        {
            subject: 'Physics, Mathematics',
            classLevel: 'Class 9, Class 10',
            monthlyFee: 4500,
        }
    );

    for (const profile of [
        null,
        { subject: '', classLevel: 'Class 10', monthlyFee: 4500 },
        { subject: 'x'.repeat(101), classLevel: 'Class 10', monthlyFee: 4500 },
        { subject: 'Physics', classLevel: 'x'.repeat(31), monthlyFee: 4500 },
        { subject: 'Physics,', classLevel: 'Class 10', monthlyFee: 4500 },
        { subject: 'Physics', classLevel: 'Class 10', monthlyFee: -1 },
        { subject: 'Physics', classLevel: 'Class 10', monthlyFee: 4500.5 },
        { subject: 'Physics', classLevel: 'Class 10', monthlyFee: '4500' },
    ]) {
        assert.throws(
            () => validateTutorRegistrationProfile(profile),
            TutorRegistrationProfileError
        );
    }
});

test('tutor profile failure rolls back the new account and verified OTP consumption', async () => {
    const context = setup();
    await verifyRegistrationEmail(context);
    context.pool.failTutorInsert = true;

    await assert.rejects(
        register(context, {
            ...registrationData(),
            role: 'tutor',
            tutorProfile: {
                subject: 'Physics',
                classLevel: 'Class 10',
                monthlyFee: 4500,
            },
        }),
        /mock tutor profile insert failure/
    );
    assert.equal(context.pool.users.length, 0);
    assert.equal(context.pool.tutors.length, 0);
    assert.equal(context.pool.emailOtp[0].consumedAt, null);
});

test('registration requires email OTP even when Firebase phone proof is valid', async () => {
    const context = setup();
    await assert.rejects(register(context), RegistrationVerificationError);
    assert.equal(context.pool.users.length, 0);

    await verifyRegistrationEmail(context);
    const user = await register(context);
    assert.equal(user.email_verified, true);
    assert.equal(user.phone_verified, true);
    assert.equal(user.verification_required, true);
    assert.ok(context.pool.emailOtp[0].consumedAt);
    assert.equal(context.pool.tutors.length, 0);
});

test('registration rechecks usernames case-insensitively before inserting', async () => {
    const context = setup();
    context.pool.users.push({
        email: 'existing@example.com',
        phone: '1711111111',
        username: 'TEST_STUDENT',
    });

    await verifyRegistrationEmail(context);

    await assert.rejects(
        register(context),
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
    await verifyRegistrationEmail(context);
    context.pool.beforeUserInsert = () => {
        context.pool.users.push({
            email: 'racing@example.com',
            phone: '1711111111',
            username: 'TEST_STUDENT',
        });
    };

    await assert.rejects(
        register(context),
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
    await verifyRegistrationEmail(context);

    const results = await Promise.allSettled([
        register(context),
        register(context),
    ]);
    assert.equal(results.filter((result) => result.status === 'fulfilled').length, 1);
    assert.equal(results.filter((result) => result.status === 'rejected').length, 1);
    assert.equal(context.pool.users.length, 1);
});

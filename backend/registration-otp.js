const crypto = require('crypto');

const EMAIL_CHANNEL = {
    name: 'email',
    table: 'email_otp_codes',
    column: 'email',
    where: 'LOWER(email) = LOWER($1)',
    lock: 'registration-email-otp',
};

class EmailConfigurationError extends Error {}

function retryAfterSeconds(timestamp, intervalMs) {
    const remaining = intervalMs - (Date.now() - new Date(timestamp).getTime());
    return Math.max(1, Math.ceil(remaining / 1000));
}

function normalizeEmail(email) {
    return typeof email === 'string' ? email.trim().toLowerCase() : '';
}

function hashOtp(secret, target, code) {
    return crypto
        .createHmac('sha256', secret)
        .update(`registration:${target}:${code}`)
        .digest('hex');
}

function hashesMatch(expectedHash, submittedHash) {
    const expected = Buffer.from(expectedHash, 'hex');
    const submitted = Buffer.from(submittedHash, 'hex');
    return expected.length === submitted.length &&
        crypto.timingSafeEqual(expected, submitted);
}

function createRegistrationOtpHandlers({
    pool,
    sendEmail,
    secret,
    emailHash = (email, code) => hashOtp(secret, email, code),
}) {
    async function requestCode(channel, req, res) {
        const email = normalizeEmail(req.body?.email);
        const target = email;

        if (
            !email || email.length > 255 ||
            !/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)
        ) {
            return res.status(400).json({
                success: false,
                message: 'Please provide a valid email address.',
            });
        }

        let client;
        let rejection;
        let code;
        let codeHash;
        try {
            client = await pool.connect();
            await client.query('BEGIN');
            await client.query(
                'SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))',
                [channel.lock, target]
            );
            await client.query(
                `DELETE FROM ${channel.table}
                 WHERE ${channel.where}
                   AND created_at <= NOW() - INTERVAL '1 hour'`,
                [target]
            );

            const rate = await client.query(
                `SELECT COUNT(*)::int AS hourly_count,
                        MAX(created_at) AS last_sent,
                        MIN(created_at) AS oldest_sent
                 FROM ${channel.table}
                 WHERE ${channel.where}
                   AND created_at > NOW() - INTERVAL '1 hour'`,
                [target]
            );
            const stats = rate.rows[0];
            const hourlyCount = Number(stats?.hourly_count || 0);
            const lastSent = stats?.last_sent
                ? new Date(stats.last_sent).getTime()
                : 0;
            if (hourlyCount >= 5) {
                rejection = {
                    status: 429,
                    message: 'Too many code requests. Try again in an hour.',
                    retryAfterSeconds: retryAfterSeconds(
                        stats.oldest_sent,
                        60 * 60 * 1000
                    ),
                };
            } else if (lastSent && Date.now() - lastSent < 60000) {
                rejection = {
                    status: 429,
                    message: 'Please wait 60 seconds before requesting another code.',
                    retryAfterSeconds: retryAfterSeconds(
                        stats.last_sent,
                        60 * 1000
                    ),
                };
            } else {
                const existing = await client.query(
                    'SELECT 1 FROM users WHERE LOWER(email) = LOWER($1) LIMIT 1',
                    [email]
                );

                if (existing.rows.length) {
                    rejection = {
                        status: 409,
                        message: 'This email is already registered.',
                    };
                } else {
                    code = String(crypto.randomInt(0, 1000000))
                        .padStart(6, '0');
                    codeHash = emailHash(email, code);

                    await client.query(
                        `UPDATE ${channel.table}
                         SET consumed_at = NOW()
                         WHERE ${channel.where}
                           AND consumed_at IS NULL`,
                        [target]
                    );
                    await client.query(
                        `INSERT INTO ${channel.table}
                            (${channel.column}, code_hash, expires_at, attempts)
                         VALUES ($1, $2, NOW() + INTERVAL '5 minutes', 0)`,
                        [target, codeHash]
                    );
                }
            }

            await client.query(rejection ? 'ROLLBACK' : 'COMMIT');
        } catch (_) {
            if (client) {
                try {
                    await client.query('ROLLBACK');
                } catch (_) {
                    console.error('Registration OTP rollback failed.');
                }
            }
            console.error('Registration OTP request failed.');
            return res.status(500).json({
                success: false,
                message: 'Could not process the verification request.',
            });
        } finally {
            if (client) client.release();
        }

        if (rejection) {
            return res.status(rejection.status).json({
                success: false,
                message: rejection.message,
                ...(rejection.retryAfterSeconds
                    ? { retry_after_seconds: rejection.retryAfterSeconds }
                    : {}),
            });
        }

        try {
            await sendEmail({
                to: email,
                code,
                subject: 'SmartTutor email verification code',
            });
        } catch (error) {
            try {
                await pool.query(
                    `UPDATE ${channel.table}
                     SET consumed_at = COALESCE(consumed_at, NOW())
                     WHERE ${channel.where}
                       AND code_hash = $2`,
                    [target, codeHash]
                );
            } catch (_) {
                console.error('Failed to invalidate undelivered OTP.');
            }
            console.error(
                'Email OTP delivery failed.'
            );
            const notConfigured = error instanceof EmailConfigurationError;
            return res.status(notConfigured ? 503 : 502).json({
                success: false,
                message: notConfigured
                    ? 'Email verification is not configured. Contact support.'
                    : 'Could not deliver the verification code. Please try again later.',
                retry_after_seconds: 60,
            });
        }

        return res.json({
            success: true,
            message: 'A verification code has been sent to your email.',
        });
    }

    async function verifyCode(channel, req, res) {
        const email = normalizeEmail(req.body?.email);
        const target = email;
        const code = typeof req.body?.code === 'string'
            ? req.body.code.trim()
            : '';

        if (
            !target ||
            email.length > 255 ||
            !/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email) ||
            !/^\d{6}$/.test(code)
        ) {
            return res.status(400).json({
                success: false,
                message: 'A valid contact and 6-digit code are required.',
            });
        }

        let client;
        let result;
        let statusCode = 200;
        try {
            client = await pool.connect();
            await client.query('BEGIN');
            await client.query(
                'SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))',
                [channel.lock, target]
            );
            const found = await client.query(
                `SELECT id, code_hash, attempts
                 FROM ${channel.table}
                 WHERE ${channel.where}
                   AND expires_at > NOW()
                   AND consumed_at IS NULL
                   AND verified_at IS NULL
                   AND attempts < 5
                 ORDER BY created_at DESC
                 LIMIT 1
                 FOR UPDATE`,
                [target]
            );

            if (!found.rows.length) {
                statusCode = 400;
                result = {
                    success: false,
                    message: 'The code is invalid, expired, used, or has reached its attempt limit.',
                };
                await client.query('ROLLBACK');
            } else {
                const otp = found.rows[0];
                const submittedHash = emailHash(email, code);
                if (!hashesMatch(otp.code_hash, submittedHash)) {
                    const attempts = await client.query(
                        `UPDATE ${channel.table}
                         SET attempts = attempts + 1
                         WHERE id = $1
                           AND verified_at IS NULL
                           AND consumed_at IS NULL
                           AND attempts < 5
                         RETURNING attempts`,
                        [otp.id]
                    );
                    statusCode = 400;
                    result = {
                        success: false,
                        message: Number(attempts.rows[0]?.attempts) >= 5
                            ? 'Too many incorrect codes. Request a new code.'
                            : 'Incorrect verification code.',
                    };
                    await client.query('COMMIT');
                } else {
                    await client.query(
                        `UPDATE ${channel.table}
                         SET verified_at = NOW()
                         WHERE id = $1
                           AND verified_at IS NULL
                           AND consumed_at IS NULL`,
                        [otp.id]
                    );
                    result = {
                        success: true,
                        message: 'Email verified.',
                    };
                    await client.query('COMMIT');
                }
            }
        } catch (_) {
            if (client) {
                try {
                    await client.query('ROLLBACK');
                } catch (_) {
                    console.error('Registration OTP rollback failed.');
                }
            }
            console.error('Registration OTP verification failed.');
            return res.status(500).json({
                success: false,
                message: 'Could not verify the code. Please try again.',
            });
        } finally {
            if (client) client.release();
        }

        return res.status(statusCode).json(result);
    }

    return {
        requestEmail: (req, res) => requestCode(EMAIL_CHANNEL, req, res),
        verifyEmail: (req, res) => verifyCode(EMAIL_CHANNEL, req, res),
    };
}

module.exports = {
    createRegistrationOtpHandlers,
    normalizeEmail,
    EmailConfigurationError,
};

const {
    isUsernameAvailable,
    UsernameConflictError,
} = require('./auth-username');

class RegistrationVerificationError extends Error {
    constructor() {
        super(
            'Email and phone verification are required or have expired. Request new codes and verify both again.'
        );
        this.code = 'REGISTRATION_VERIFICATION_REQUIRED';
    }
}

async function registerWithVerifiedOtps(pool, data) {
    const client = await pool.connect();
    try {
        await client.query('BEGIN');
        if (!(await isUsernameAvailable(client, data.username))) {
            throw new UsernameConflictError();
        }
        await client.query(
            'SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))',
            ['registration-email-otp', data.email]
        );
        await client.query(
            'SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))',
            ['registration-phone-otp', data.phoneE164]
        );

        const emailOtp = await client.query(
            `SELECT id
             FROM email_otp_codes
             WHERE LOWER(email) = LOWER($1)
               AND verified_at IS NOT NULL
               AND consumed_at IS NULL
               AND expires_at > NOW()
               AND attempts < 5
             ORDER BY verified_at DESC
             LIMIT 1
             FOR UPDATE`,
            [data.email]
        );
        const phoneOtp = await client.query(
            `SELECT id
             FROM phone_otp_codes
             WHERE phone = $1
               AND verified_at IS NOT NULL
               AND consumed_at IS NULL
               AND expires_at > NOW()
               AND attempts < 5
             ORDER BY verified_at DESC
             LIMIT 1
             FOR UPDATE`,
            [data.phoneE164]
        );

        if (!emailOtp.rows.length || !phoneOtp.rows.length) {
            throw new RegistrationVerificationError();
        }

        const emailId = emailOtp.rows[0].id;
        const phoneId = phoneOtp.rows[0].id;
        const consumedEmail = await client.query(
            `UPDATE email_otp_codes
             SET consumed_at = NOW()
             WHERE id = $1
               AND verified_at IS NOT NULL
               AND consumed_at IS NULL
             RETURNING id`,
            [emailId]
        );
        const consumedPhone = await client.query(
            `UPDATE phone_otp_codes
             SET consumed_at = NOW()
             WHERE id = $1
               AND verified_at IS NOT NULL
               AND consumed_at IS NULL
             RETURNING id`,
            [phoneId]
        );
        if (!consumedEmail.rows.length || !consumedPhone.rows.length) {
            throw new RegistrationVerificationError();
        }

        const inserted = await client.query(
            `INSERT INTO users
                (full_name, username, email, phone, password_hash,
                 role, area, grade, teaching_mode,
                 email_verified, phone_verified, verification_required)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, TRUE, TRUE, TRUE)
             RETURNING id, full_name, username, email, phone,
                       role, area, grade, teaching_mode,
                       email_verified, phone_verified, created_at`,
            [
                data.fullName,
                data.username,
                data.email,
                data.phone,
                data.passwordHash,
                data.role,
                data.area,
                data.grade,
                data.teachingMode,
            ]
        );

        await client.query('COMMIT');
        return inserted.rows[0];
    } catch (error) {
        try {
            await client.query('ROLLBACK');
        } catch (_) {
            console.error('Registration transaction rollback failed.');
        }
        throw error;
    } finally {
        client.release();
    }
}

module.exports = {
    RegistrationVerificationError,
    registerWithVerifiedOtps,
};

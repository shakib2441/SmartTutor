const {
    isUsernameAvailable,
    UsernameConflictError,
} = require('./auth-username');
const { normalizePhone } = require('./phone-numbers');

class RegistrationVerificationError extends Error {
    constructor() {
        super(
            'Email verification is required or has expired. Request a new email code and verify it again.'
        );
        this.code = 'REGISTRATION_VERIFICATION_REQUIRED';
    }
}

class FirebasePhoneVerificationError extends Error {
    constructor() {
        super('Firebase phone verification is required or could not be validated.');
        this.code = 'FIREBASE_PHONE_VERIFICATION_FAILED';
    }
}

class PhoneNumberMismatchError extends Error {
    constructor() {
        super('The Firebase-verified phone number does not match the registration phone.');
        this.code = 'PHONE_NUMBER_MISMATCH';
    }
}

class PhoneAlreadyRegisteredError extends Error {
    constructor() {
        super('This phone number is already registered.');
        this.code = 'PHONE_ALREADY_REGISTERED';
    }
}

class TutorRegistrationProfileError extends Error {
    constructor() {
        super(
            'Tutor subjects (max 100 characters), class levels (max 30 characters), and a non-negative whole-number monthly fee are required.'
        );
        this.code = 'INVALID_TUTOR_PROFILE';
    }
}

function normalizeTutorField(value, maxLength) {
    if (typeof value !== 'string') {
        throw new TutorRegistrationProfileError();
    }
    const entries = value.split(',').map((entry) => entry.trim());
    const normalized = entries.join(', ');
    if (
        entries.some((entry) => !entry) ||
        normalized.length > maxLength
    ) {
        throw new TutorRegistrationProfileError();
    }
    return normalized;
}

function validateTutorRegistrationProfile(profile) {
    if (
        !profile ||
        typeof profile !== 'object' ||
        typeof profile.monthlyFee !== 'number' ||
        !Number.isSafeInteger(profile.monthlyFee) ||
        profile.monthlyFee < 0
    ) {
        throw new TutorRegistrationProfileError();
    }
    return {
        subject: normalizeTutorField(profile.subject, 100),
        classLevel: normalizeTutorField(profile.classLevel, 30),
        monthlyFee: profile.monthlyFee,
    };
}

async function registerWithVerifiedOtps(
    pool,
    data,
    verifyFirebasePhoneToken,
) {
    const tutorProfile = data.role === 'tutor'
        ? validateTutorRegistrationProfile(data.tutorProfile)
        : null;
    if (
        typeof verifyFirebasePhoneToken !== 'function' ||
        typeof data.firebasePhoneIdToken !== 'string' ||
        !data.firebasePhoneIdToken.trim()
    ) {
        throw new FirebasePhoneVerificationError();
    }

    let verifiedPhone;
    try {
        verifiedPhone = normalizePhone(
            await verifyFirebasePhoneToken(data.firebasePhoneIdToken),
        );
    } catch (error) {
        if (error.code === 'FIREBASE_ADMIN_NOT_CONFIGURED') throw error;
        throw new FirebasePhoneVerificationError();
    }
    const submittedPhone = normalizePhone(data.phone);
    if (!verifiedPhone || !submittedPhone ||
        verifiedPhone.e164 !== submittedPhone.e164) {
        throw new PhoneNumberMismatchError();
    }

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
            ['registration-phone-firebase', verifiedPhone.e164]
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
        if (!emailOtp.rows.length) {
            throw new RegistrationVerificationError();
        }

        const emailId = emailOtp.rows[0].id;
        const consumedEmail = await client.query(
            `UPDATE email_otp_codes
             SET consumed_at = NOW()
             WHERE id = $1
               AND verified_at IS NOT NULL
               AND consumed_at IS NULL
             RETURNING id`,
            [emailId]
        );
        if (!consumedEmail.rows.length) {
            throw new RegistrationVerificationError();
        }

        const existingPhone = await client.query(
            `SELECT 1
             FROM users
             WHERE RIGHT(
                 regexp_replace(COALESCE(phone, ''), '[^0-9]', '', 'g'),
                 10
             ) = $1
             LIMIT 1`,
            [verifiedPhone.local],
        );
        if (existingPhone.rows.length) {
            throw new PhoneAlreadyRegisteredError();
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
                verifiedPhone.local,
                data.passwordHash,
                data.role,
                data.area,
                data.grade,
                data.teachingMode,
            ]
        );

        if (tutorProfile) {
            await client.query(
                `INSERT INTO tutors
                    (user_id, name, subject, class_level, location, monthly_fee)
                 VALUES ($1, $2, $3, $4, $5, $6)`,
                [
                    inserted.rows[0].id,
                    data.fullName,
                    tutorProfile.subject,
                    tutorProfile.classLevel,
                    data.area,
                    tutorProfile.monthlyFee,
                ]
            );
        }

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
    FirebasePhoneVerificationError,
    PhoneNumberMismatchError,
    PhoneAlreadyRegisteredError,
    TutorRegistrationProfileError,
    registerWithVerifiedOtps,
    validateTutorRegistrationProfile,
};

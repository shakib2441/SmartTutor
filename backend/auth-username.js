const USERNAME_CONSTRAINT = 'users_username_unique';
const USERNAME_CONFLICT_MESSAGE =
    'This username is already in use. Please choose another.';

function normalizeUsername(username) {
    return typeof username === 'string' ? username.trim() : '';
}

function isValidUsername(username) {
    return /^[A-Za-z][A-Za-z0-9_]{3,19}$/.test(username);
}

async function isUsernameAvailable(queryable, username) {
    const result = await queryable.query(
        `SELECT EXISTS (
            SELECT 1
            FROM users
            WHERE LOWER(username) = LOWER($1)
        ) AS taken`,
        [username]
    );
    return !result.rows[0].taken;
}

class UsernameConflictError extends Error {
    constructor() {
        super(USERNAME_CONFLICT_MESSAGE);
        this.code = '23505';
        this.constraint = USERNAME_CONSTRAINT;
    }
}

function createUsernameAvailabilityHandler(pool) {
    return async (req, res) => {
        const username = normalizeUsername(req.query.username);

        if (!isValidUsername(username)) {
            return res.status(400).json({
                success: false,
                available: false,
                message:
                    'Username must be 4-20 characters, start with a letter, and use only letters, numbers or underscores',
            });
        }

        try {
            const available = await isUsernameAvailable(pool, username);

            return res.json({
                success: true,
                available,
            });
        } catch (error) {
            console.error('Username availability check failed:', error.message);

            return res.status(500).json({
                success: false,
                available: false,
                message: 'Unable to check username right now.',
            });
        }
    };
}

function registrationConflictMessage(error) {
    if (error.code !== '23505') {
        return null;
    }

    const messages = {
        [USERNAME_CONSTRAINT]: USERNAME_CONFLICT_MESSAGE,
        users_email_unique: 'This email is already registered.',
        users_phone_unique: 'This phone number is already registered.',
    };
    return messages[error.constraint] ||
        'Email, username or phone number already exists';
}

module.exports = {
    createUsernameAvailabilityHandler,
    isUsernameAvailable,
    isValidUsername,
    normalizeUsername,
    registrationConflictMessage,
    UsernameConflictError,
};

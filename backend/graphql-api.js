const { GraphQLError, buildSchema } = require('graphql');
const { createHandler } = require('graphql-http/lib/use/express');
const jwt = require('jsonwebtoken');

const MAX_PAGE_SIZE = 50;
const FILTERS = [
    ['subject', 'subject', 60],
    ['classLevel', 'class_level', 30],
    ['location', 'location', 60],
];

const schema = buildSchema(`
    type Tutor {
        id: Int!
        name: String!
        subject: String!
        classLevel: String!
        location: String!
        monthlyFee: Float!
        rating: Float!
        isAvailable: Boolean!
        education: String
        experienceYears: Int
        introVideoUrl: String
    }

    type TutorPage {
        items: [Tutor!]!
        total: Int!
        page: Int!
        limit: Int!
        totalPages: Int!
    }

    type Query {
        tutors(
            page: Int = 1
            limit: Int = 10
            subject: String
            classLevel: String
            location: String
            isAvailable: Boolean
        ): TutorPage!
        tutor(id: Int!): Tutor
    }

    input CreateTutorInput {
        subject: String!
        classLevel: String!
        monthlyFee: Float!
        education: String
        experienceYears: Int
        latitude: Float
        longitude: Float
    }

    input UpdateTutorInput {
        subject: String
        classLevel: String
        location: String
        monthlyFee: Float
        isAvailable: Boolean
        education: String
        experienceYears: Int
        introVideoUrl: String
    }

    type Mutation {
        createTutor(input: CreateTutorInput!): Tutor!
        updateTutor(id: Int!, input: UpdateTutorInput!): Tutor!
        deleteTutor(id: Int!): Tutor!
    }
`);

function invalidInput(message) {
    return new GraphQLError(message, {
        extensions: { code: 'BAD_USER_INPUT' },
    });
}

function safeDatabaseError(operation, error) {
    // Keep database details in server logs only; return a stable public error.
    console.error(`[GraphQL] ${operation} failed:`, error.message);
    const message = operation === 'Tutor count query' ||
        operation === 'Tutor list query' ||
        operation === 'Tutor lookup'
        ? 'Unable to load tutor data.'
        : 'Unable to save tutor data.';
    return new GraphQLError(message, {
        extensions: { code: 'INTERNAL_SERVER_ERROR' },
    });
}

function validatePage(page, limit) {
    if (!Number.isSafeInteger(page) || page < 1) {
        throw invalidInput('page must be a positive integer.');
    }
    if (!Number.isSafeInteger(limit) || limit < 1 || limit > MAX_PAGE_SIZE) {
        throw invalidInput(`limit must be between 1 and ${MAX_PAGE_SIZE}.`);
    }
}

function validateFilter(value, name, maximumLength) {
    if (value === undefined || value === null) return null;
    if (typeof value !== 'string') {
        throw invalidInput(`${name} must be a string.`);
    }

    const normalized = value.trim();
    if (!normalized || [...normalized].length > maximumLength) {
        throw invalidInput(
            `${name} must contain 1 to ${maximumLength} characters.`,
        );
    }
    return normalized;
}

function toTutor(row) {
    return {
        id: Number(row.id),
        name: row.name,
        subject: row.subject,
        classLevel: row.classLevel,
        location: row.location,
        monthlyFee: Number(row.monthlyFee),
        rating: Number(row.rating),
        isAvailable: row.isAvailable,
        education: row.education,
        experienceYears:
            row.experienceYears == null ? null : Number(row.experienceYears),
        introVideoUrl: row.introVideoUrl,
    };
}

function authenticateTutor(context) {
    const authorization = context.req?.headers?.authorization;
    if (typeof authorization !== 'string' || !authorization.startsWith('Bearer ')) {
        throw new GraphQLError('Authentication token is required.', {
            extensions: { code: 'UNAUTHENTICATED' },
        });
    }

    const token = authorization.slice(7).trim();
    if (!token || !process.env.JWT_SECRET) {
        throw new GraphQLError('Invalid authentication token.', {
            extensions: { code: 'UNAUTHENTICATED' },
        });
    }

    let decoded;
    try {
        decoded = jwt.verify(token, process.env.JWT_SECRET, {
            issuer: 'smarttutor-api',
            audience: 'smarttutor-app',
        });
    } catch (error) {
        throw new GraphQLError('Invalid authentication token.', {
            extensions: { code: 'UNAUTHENTICATED' },
        });
    }

    if (
        typeof decoded === 'string' ||
        !decoded.sub ||
        !Number.isSafeInteger(Number(decoded.sub)) ||
        Number(decoded.sub) < 1
    ) {
        throw new GraphQLError('Invalid authentication token.', {
            extensions: { code: 'UNAUTHENTICATED' },
        });
    }
    if (decoded.role !== 'tutor') {
        throw new GraphQLError('Only tutor accounts can modify tutor profiles.', {
            extensions: { code: 'FORBIDDEN' },
        });
    }

    return Number(decoded.sub);
}

function validateTutorInput(input, { creating = false } = {}) {
    const normalized = { ...input };
    for (const field of ['subject', 'classLevel']) {
        if (!(field in input)) continue;
        const value = input[field];
        const maxLength = field === 'subject' ? 100 : 30;
        if (
            typeof value !== 'string' ||
            !value.trim() ||
            value.trim().length > maxLength
        ) {
            throw invalidInput(`${field} must contain 1 to ${maxLength} characters.`);
        }
        normalized[field] = value.trim();
    }

    if ('monthlyFee' in input &&
        (!Number.isSafeInteger(input.monthlyFee) || input.monthlyFee < 0)) {
        throw invalidInput('monthlyFee must be a non-negative whole number.');
    }
    if ('education' in input && input.education != null) {
        if (typeof input.education !== 'string' || input.education.trim().length > 150) {
            throw invalidInput('education must be a string of up to 150 characters.');
        }
        normalized.education = input.education.trim() || null;
    }
    if ('experienceYears' in input && input.experienceYears != null &&
        (!Number.isInteger(input.experienceYears) ||
            input.experienceYears < 0 || input.experienceYears > 60)) {
        throw invalidInput('experienceYears must be between 0 and 60.');
    }
    if ('location' in input) {
        if (typeof input.location !== 'string' || !input.location.trim()) {
            throw invalidInput('location must be a non-empty string.');
        }
        normalized.location = input.location.trim();
    }
    if ('isAvailable' in input && typeof input.isAvailable !== 'boolean') {
        throw invalidInput('isAvailable must be a boolean.');
    }
    if ('introVideoUrl' in input && input.introVideoUrl != null &&
        typeof input.introVideoUrl !== 'string') {
        throw invalidInput('introVideoUrl must be a string.');
    }
    if (creating) {
        const hasLatitude = input.latitude != null;
        const hasLongitude = input.longitude != null;
        if (
            hasLatitude !== hasLongitude ||
            (hasLatitude &&
                (!Number.isFinite(input.latitude) ||
                    input.latitude < -90 || input.latitude > 90)) ||
            (hasLongitude &&
                (!Number.isFinite(input.longitude) ||
                    input.longitude < -180 || input.longitude > 180))
        ) {
            throw invalidInput('Valid latitude and longitude must be provided together.');
        }
    } else if (Object.keys(input).length === 0) {
        throw invalidInput('At least one tutor profile field must be provided.');
    }
    return normalized;
}

async function createTutor(pool, args, context) {
    const userId = authenticateTutor(context);
    const input = validateTutorInput(args.input, { creating: true });

    try {
        const user = await pool.query(
            `SELECT full_name, area
             FROM users
             WHERE id = $1 AND role = 'tutor'`,
            [userId],
        );
        if (!user.rows[0]) {
            throw new GraphQLError('Tutor account not found.', {
                extensions: { code: 'FORBIDDEN' },
            });
        }

        const result = await pool.query(
            `INSERT INTO tutors
                (user_id, name, subject, class_level, location, monthly_fee,
                 education, experience_years, latitude, longitude)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
             RETURNING id, name, subject, class_level AS "classLevel",
                       location, monthly_fee AS "monthlyFee", rating,
                       is_available AS "isAvailable", education,
                       experience_years AS "experienceYears",
                       intro_video_url AS "introVideoUrl"`,
            [
                userId,
                user.rows[0].full_name,
                input.subject,
                input.classLevel,
                user.rows[0].area,
                input.monthlyFee,
                input.education?.trim() || null,
                input.experienceYears ?? null,
                input.latitude ?? null,
                input.longitude ?? null,
            ],
        );
        return toTutor(result.rows[0]);
    } catch (error) {
        if (error instanceof GraphQLError) throw error;
        if (error.code === '23505') {
            throw new GraphQLError('You already have a tutor profile.', {
                extensions: { code: 'CONFLICT' },
            });
        }
        throw safeDatabaseError('Tutor profile creation', error);
    }
}

const UPDATE_FIELDS = {
    subject: 'subject',
    classLevel: 'class_level',
    location: 'location',
    monthlyFee: 'monthly_fee',
    isAvailable: 'is_available',
    education: 'education',
    experienceYears: 'experience_years',
    introVideoUrl: 'intro_video_url',
};

function tutorReturningClause() {
    return `RETURNING id, name, subject, class_level AS "classLevel",
                   location, monthly_fee AS "monthlyFee", rating,
                   is_available AS "isAvailable", education,
                   experience_years AS "experienceYears",
                   intro_video_url AS "introVideoUrl"`;
}

async function updateTutor(pool, args, context) {
    const userId = authenticateTutor(context);
    if (!Number.isSafeInteger(args.id) || args.id < 1) {
        throw invalidInput('id must be a positive integer.');
    }
    const input = validateTutorInput(args.input);
    const fields = Object.keys(input).filter((field) => field in UPDATE_FIELDS);
    const values = fields.map((field) => input[field]);
    values.push(args.id, userId);
    const assignments = fields.map(
        (field, index) => `${UPDATE_FIELDS[field]} = $${index + 1}`,
    );

    try {
        const result = await pool.query(
            `UPDATE tutors
             SET ${assignments.join(', ')}
             WHERE id = $${values.length - 1}
               AND user_id = $${values.length}
               AND EXISTS (
                   SELECT 1 FROM users u
                   WHERE u.id = $${values.length} AND u.role = 'tutor'
               )
             ${tutorReturningClause()}`,
            values,
        );
        if (!result.rows[0]) {
            throw new GraphQLError('Tutor profile not found or not owned by this account.', {
                extensions: { code: 'FORBIDDEN' },
            });
        }
        return toTutor(result.rows[0]);
    } catch (error) {
        if (error instanceof GraphQLError) throw error;
        throw safeDatabaseError('Tutor profile update', error);
    }
}

async function deleteTutor(pool, args, context) {
    const userId = authenticateTutor(context);
    if (!Number.isSafeInteger(args.id) || args.id < 1) {
        throw invalidInput('id must be a positive integer.');
    }

    try {
        const result = await pool.query(
            `UPDATE tutors
             SET is_available = FALSE
             WHERE id = $1
               AND user_id = $2
               AND EXISTS (
                   SELECT 1 FROM users u
                   WHERE u.id = $2 AND u.role = 'tutor'
               )
             ${tutorReturningClause()}`,
            [args.id, userId],
        );
        if (!result.rows[0]) {
            throw new GraphQLError('Tutor profile not found or not owned by this account.', {
                extensions: { code: 'FORBIDDEN' },
            });
        }
        return toTutor(result.rows[0]);
    } catch (error) {
        if (error instanceof GraphQLError) throw error;
        throw safeDatabaseError('Tutor profile deactivation', error);
    }
}

async function fetchTutorPage(pool, args) {
    const { page = 1, limit = 10, isAvailable } = args;
    validatePage(page, limit);

    const conditions = [];
    const values = [];

    for (const [argument, column, maximumLength] of FILTERS) {
        const value = validateFilter(args[argument], argument, maximumLength);
        if (value !== null) {
            values.push(value);
            if (column === 'subject' || column === 'class_level') {
                conditions.push(
                    `EXISTS (
                        SELECT 1
                        FROM unnest(string_to_array(t.${column}, ',')) AS tutor_value(value)
                        WHERE LOWER(TRIM(tutor_value.value)) = LOWER($${values.length})
                    )`
                );
            } else {
                conditions.push(`t.${column} ILIKE $${values.length}`);
            }
        }
    }

    if (isAvailable !== undefined && isAvailable !== null) {
        values.push(isAvailable);
        conditions.push(`t.is_available = $${values.length}`);
    }

    const whereClause = conditions.length
        ? `WHERE ${conditions.join(' AND ')}`
        : '';

    let countResult;
    try {
        countResult = await pool.query(
            `SELECT COUNT(*)::int AS total FROM tutors t ${whereClause}`,
            values,
        );
    } catch (error) {
        throw safeDatabaseError('Tutor count query', error);
    }

    const total = Number(countResult.rows[0]?.total ?? 0);
    const offset = (page - 1) * limit;
    const queryValues = [...values, limit, offset];
    const limitParameter = values.length + 1;
    const offsetParameter = values.length + 2;

    let result;
    try {
        result = await pool.query(
            `SELECT
                t.id,
                t.name,
                t.subject,
                t.class_level AS "classLevel",
                t.location,
                t.monthly_fee AS "monthlyFee",
                t.rating,
                t.is_available AS "isAvailable",
                t.education,
                t.experience_years AS "experienceYears",
                t.intro_video_url AS "introVideoUrl"
             FROM tutors t
             ${whereClause}
             ORDER BY t.rating DESC, t.id ASC
             LIMIT $${limitParameter}
             OFFSET $${offsetParameter}`,
            queryValues,
        );
    } catch (error) {
        throw safeDatabaseError('Tutor list query', error);
    }

    return {
        items: result.rows.map(toTutor),
        total,
        page,
        limit,
        totalPages: Math.ceil(total / limit),
    };
}

async function fetchTutor(pool, id) {
    if (!Number.isSafeInteger(id) || id < 1) {
        throw invalidInput('id must be a positive integer.');
    }

    try {
        const result = await pool.query(
            `SELECT
                t.id,
                t.name,
                t.subject,
                t.class_level AS "classLevel",
                t.location,
                t.monthly_fee AS "monthlyFee",
                t.rating,
                t.is_available AS "isAvailable",
                t.education,
                t.experience_years AS "experienceYears",
                t.intro_video_url AS "introVideoUrl"
             FROM tutors t
             WHERE t.id = $1`,
            [id],
        );

        return result.rows[0] ? toTutor(result.rows[0]) : null;
    } catch (error) {
        throw safeDatabaseError('Tutor lookup', error);
    }
}

function createTutorGraphqlHandler(pool) {
    const rootValue = {
        tutors: (args) => fetchTutorPage(pool, args),
        tutor: ({ id }) => fetchTutor(pool, id),
        createTutor: (args, context) => createTutor(pool, args, context),
        updateTutor: (args, context) => updateTutor(pool, args, context),
        deleteTutor: (args, context) => deleteTutor(pool, args, context),
    };

    return createHandler({
        schema,
        rootValue,
        context: (req) => ({ req }),
    });
}

module.exports = { createTutorGraphqlHandler };

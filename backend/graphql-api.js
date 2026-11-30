const { GraphQLError, buildSchema } = require('graphql');
const { createHandler } = require('graphql-http/lib/use/express');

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
`);

function invalidInput(message) {
    return new GraphQLError(message, {
        extensions: { code: 'BAD_USER_INPUT' },
    });
}

function safeDatabaseError(operation, error) {
    // Keep database details in server logs only; return a stable public error.
    console.error(`[GraphQL] ${operation} failed:`, error.message);
    return new GraphQLError('Unable to load tutor data.', {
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

async function fetchTutorPage(pool, args) {
    const { page = 1, limit = 10, isAvailable } = args;
    validatePage(page, limit);

    const conditions = [];
    const values = [];

    for (const [argument, column, maximumLength] of FILTERS) {
        const value = validateFilter(args[argument], argument, maximumLength);
        if (value !== null) {
            values.push(value);
            conditions.push(`t.${column} ILIKE $${values.length}`);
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
    };

    return createHandler({ schema, rootValue });
}

module.exports = { createTutorGraphqlHandler };

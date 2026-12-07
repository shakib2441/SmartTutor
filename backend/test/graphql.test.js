const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { afterEach, beforeEach, test } = require('node:test');
const express = require('express');
const jwt = require('jsonwebtoken');
const { createTutorGraphqlHandler } = require('../graphql-api');

const tutorRow = {
    id: 3,
    name: 'Ayesha Rahman',
    subject: 'Mathematics',
    classLevel: 'Class 10',
    location: 'Chattogram',
    monthlyFee: '3500.00',
    rating: '4.80',
    isAvailable: true,
    education: 'BSc Mathematics',
    experienceYears: 4,
    introVideoUrl: 'https://youtu.be/example',
};

let server;
let baseUrl;
let calls;
let databaseFailure;
let duplicateProfile;
let tutorOwnerId;
let dependentRecords;
let previousJwtSecret;
const jwtSecret = 'graphql-test-jwt-secret-at-least-32-characters';

beforeEach(async () => {
    calls = [];
    databaseFailure = false;
    duplicateProfile = false;
    tutorOwnerId = 16;
    dependentRecords = ['booking', 'rating', 'comment'];
    previousJwtSecret = process.env.JWT_SECRET;
    process.env.JWT_SECRET = jwtSecret;
    const pool = {
        async query(sql, values = []) {
            calls.push({ sql, values });
            if (databaseFailure) {
                throw new Error('database password and connection details');
            }
            if (sql.includes('SELECT full_name, area')) {
                return { rows: [{ full_name: 'Ayesha Rahman', area: 'Chattogram' }] };
            }
            if (sql.includes('INSERT INTO tutors')) {
                if (duplicateProfile) {
                    const error = new Error('duplicate key');
                    error.code = '23505';
                    throw error;
                }
                return { rows: [tutorRow] };
            }
            if (sql.includes('UPDATE tutors')) {
                const ownerId = values[values.length - 1];
                const tutorId = sql.includes('SET is_available = FALSE')
                    ? values[0]
                    : values[values.length - 2];
                return tutorId === 3 && ownerId === tutorOwnerId
                    ? { rows: [tutorRow] }
                    : { rows: [] };
            }
            if (sql.includes('DELETE FROM tutors')) {
                dependentRecords = [];
                return { rows: [] };
            }
            if (sql.includes('COUNT(*)')) {
                return { rows: [{ total: 21 }] };
            }
            if (sql.includes('WHERE t.id = $1')) {
                return { rows: values[0] === 3 ? [tutorRow] : [] };
            }
            return { rows: [tutorRow] };
        },
    };

    const app = express();
    app.use(express.json());
    app.post('/graphql', createTutorGraphqlHandler(pool));
    server = createServer(app);
    await new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(0, '127.0.0.1', resolve);
    });
    baseUrl = `http://127.0.0.1:${server.address().port}/graphql`;
});

afterEach(async () => {
    if (!server) return;
    await new Promise((resolve, reject) => {
        server.close((error) => error ? reject(error) : resolve());
    });
    server = undefined;
    if (previousJwtSecret === undefined) delete process.env.JWT_SECRET;
    else process.env.JWT_SECRET = previousJwtSecret;
});

function makeToken(userId = 16, role = 'tutor') {
    return jwt.sign({ role }, jwtSecret, {
        subject: String(userId),
        issuer: 'smarttutor-api',
        audience: 'smarttutor-app',
        expiresIn: '1m',
    });
}

async function queryGraphql(query, variables, token) {
    const headers = { 'Content-Type': 'application/json' };
    if (token) headers.Authorization = `Bearer ${token}`;
    const response = await fetch(baseUrl, {
        method: 'POST',
        headers,
        body: JSON.stringify({ query, variables }),
    });
    return { response, body: await response.json() };
}

test('POST /graphql is available', async () => {
    const { response, body } = await queryGraphql('{ __typename }');

    assert.equal(response.status, 200);
    assert.deepEqual(body.data, { __typename: 'Query' });
});

test('tutors query returns typed tutor fields and pagination metadata', async () => {
    const { response, body } = await queryGraphql(`
        query {
            tutors {
                items { id name subject classLevel location monthlyFee rating isAvailable }
                total page limit totalPages
            }
        }
    `);

    assert.equal(response.status, 200);
    assert.deepEqual(body.errors, undefined);
    assert.deepEqual(body.data.tutors, {
        items: [{
            id: 3,
            name: 'Ayesha Rahman',
            subject: 'Mathematics',
            classLevel: 'Class 10',
            location: 'Chattogram',
            monthlyFee: 3500,
            rating: 4.8,
            isAvailable: true,
        }],
        total: 21,
        page: 1,
        limit: 10,
        totalPages: 3,
    });
});

test('tutor query fetches one tutor by ID', async () => {
    const { body } = await queryGraphql(`
        query { tutor(id: 3) { id name education experienceYears introVideoUrl } }
    `);

    assert.deepEqual(body.data.tutor, {
        id: 3,
        name: 'Ayesha Rahman',
        education: 'BSc Mathematics',
        experienceYears: 4,
        introVideoUrl: 'https://youtu.be/example',
    });
    assert.deepEqual(calls[0].values, [3]);
});

test('tutors query applies page and limit as parameterized SQL values', async () => {
    const { body } = await queryGraphql(`
        query($page: Int, $limit: Int) {
            tutors(page: $page, limit: $limit) { page limit totalPages }
        }
    `, { page: 2, limit: 10 });

    assert.deepEqual(body.data.tutors, {
        page: 2,
        limit: 10,
        totalPages: 3,
    });
    assert.match(calls[1].sql, /LIMIT \$1\s+OFFSET \$2/);
    assert.deepEqual(calls[1].values, [10, 10]);
});

test('subject filter is parameterized', async () => {
    await queryGraphql('{ tutors(subject: "Mathematics") { total } }');

    assert.match(calls[0].sql, /string_to_array\(t\.subject, ','\)/);
    assert.deepEqual(calls[0].values, ['Mathematics']);
});

test('class-level filter is parameterized', async () => {
    await queryGraphql('{ tutors(classLevel: "Class 10") { total } }');

    assert.match(calls[0].sql, /string_to_array\(t\.class_level, ','\)/);
    assert.deepEqual(calls[0].values, ['Class 10']);
});

test('location filter is parameterized', async () => {
    await queryGraphql('{ tutors(location: "Chattogram") { total } }');

    assert.match(calls[0].sql, /t\.location ILIKE \$1/);
    assert.deepEqual(calls[0].values, ['Chattogram']);
});

test('availability filter is parameterized', async () => {
    await queryGraphql('{ tutors(isAvailable: false) { total } }');

    assert.match(calls[0].sql, /t\.is_available = \$1/);
    assert.deepEqual(calls[0].values, [false]);
});

test('invalid tutor IDs are rejected without querying the database', async () => {
    const { body } = await queryGraphql('{ tutor(id: 0) { id } }');

    assert.equal(body.data.tutor, null);
    assert.match(body.errors[0].message, /positive integer/);
    assert.equal(calls.length, 0);
});

test('invalid pagination values are rejected without querying the database', async () => {
    for (const variables of [{ page: 0 }, { limit: 51 }]) {
        const { body } = await queryGraphql(`
            query($page: Int, $limit: Int) {
                tutors(page: $page, limit: $limit) { total }
            }
        `, variables);

        assert.ok(body.errors?.length);
    }
    assert.equal(calls.length, 0);
});

test('database errors return a safe GraphQL error without database details', async () => {
    databaseFailure = true;
    const originalError = console.error;
    console.error = () => {};

    try {
        const { body } = await queryGraphql('{ tutors { total } }');
        const responseText = JSON.stringify(body);

        assert.match(body.errors[0].message, /Unable to load tutor data/);
        assert.doesNotMatch(responseText, /password|connection details|stack/i);
    } finally {
        console.error = originalError;
    }
});

test('createTutor creates a profile for the authenticated tutor account', async () => {
    const { body } = await queryGraphql(`
        mutation($input: CreateTutorInput!) {
            createTutor(input: $input) { id name subject classLevel location monthlyFee }
        }
    `, {
        input: { subject: 'Physics', classLevel: 'Class 9', monthlyFee: 2500 },
    }, makeToken());

    assert.deepEqual(body.data.createTutor, {
        id: 3,
        name: 'Ayesha Rahman',
        subject: 'Mathematics',
        classLevel: 'Class 10',
        location: 'Chattogram',
        monthlyFee: 3500,
    });
    const insert = calls.find((call) => call.sql.includes('INSERT INTO tutors'));
    assert.equal(insert.values[0], 16);
    assert.equal(insert.values[1], 'Ayesha Rahman');
    assert.equal(insert.values[4], 'Chattogram');
    assert.doesNotMatch(insert.sql, /user_id\s*=\s*\$/);
});

test('createTutor rejects duplicate tutor profiles safely', async () => {
    duplicateProfile = true;
    const { body } = await queryGraphql(`
        mutation {
            createTutor(input: {
                subject: "Physics", classLevel: "Class 9", monthlyFee: 2500
            }) { id }
        }
    `, undefined, makeToken());

    assert.match(body.errors[0].message, /already have a tutor profile/i);
    assert.equal(body.errors[0].extensions.code, 'CONFLICT');
    assert.doesNotMatch(JSON.stringify(body), /duplicate key/i);
});

test('updateTutor updates profile fields only when the JWT owner matches', async () => {
    const { body } = await queryGraphql(`
        mutation {
            updateTutor(id: 3, input: { subject: "Physics", isAvailable: false }) {
                id subject isAvailable
            }
        }
    `, undefined, makeToken());

    assert.equal(body.data.updateTutor.id, 3);
    const update = calls.find((call) => call.sql.includes('UPDATE tutors'));
    assert.match(update.sql, /WHERE id = \$3\s+AND user_id = \$4/);
    assert.match(update.sql, /u\.id = \$4 AND u\.role = 'tutor'/);
    assert.deepEqual(update.values, ['Physics', false, 3, 16]);
});

test('updateTutor and deleteTutor reject attempts by a different tutor owner', async () => {
    for (const mutation of [
        'updateTutor(id: 3, input: { subject: "Physics" }) { id }',
        'deleteTutor(id: 3) { id }',
    ]) {
        const { body } = await queryGraphql(`mutation { ${mutation} }`, undefined, makeToken(99));
        assert.equal(body.errors[0].extensions.code, 'FORBIDDEN');
        assert.match(body.errors[0].message, /not owned/i);
    }
    assert.equal(calls.length, 2);
    assert.ok(calls.every((call) => call.sql.includes('UPDATE tutors')));
});

test('students cannot access tutor profile mutations', async () => {
    for (const mutation of [
        `createTutor(input: {
            subject: "Physics", classLevel: "Class 9", monthlyFee: 2500
        }) { id }`,
        'updateTutor(id: 3, input: { subject: "Physics" }) { id }',
        'deleteTutor(id: 3) { id }',
    ]) {
        const { body } = await queryGraphql(
            `mutation { ${mutation} }`,
            undefined,
            makeToken(16, 'student'),
        );
        assert.equal(body.errors[0].extensions.code, 'FORBIDDEN');
    }
    assert.equal(calls.length, 0);
});

test('deleteTutor safely deactivates a profile with dependent records', async () => {
    const recordsBeforeDeletion = [...dependentRecords];
    const { body } = await queryGraphql(
        'mutation { deleteTutor(id: 3) { id isAvailable } }',
        undefined,
        makeToken(),
    );

    assert.equal(body.data.deleteTutor.id, 3);
    const deletion = calls[0];
    assert.match(deletion.sql, /UPDATE tutors\s+SET is_available = FALSE/);
    assert.match(deletion.sql, /user_id = \$2/);
    assert.doesNotMatch(deletion.sql, /DELETE FROM/i);
    assert.deepEqual(deletion.values, [3, 16]);
    assert.deepEqual(dependentRecords, recordsBeforeDeletion);
});

test('all tutor mutations require a valid JWT', async () => {
    const { body } = await queryGraphql(
        'mutation { deleteTutor(id: 3) { id } }',
    );

    assert.equal(body.errors[0].extensions.code, 'UNAUTHENTICATED');
    assert.equal(calls.length, 0);
});

const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { afterEach, beforeEach, test } = require('node:test');
const express = require('express');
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

beforeEach(async () => {
    calls = [];
    databaseFailure = false;
    const pool = {
        async query(sql, values = []) {
            calls.push({ sql, values });
            if (databaseFailure) {
                throw new Error('database password and connection details');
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
});

async function queryGraphql(query, variables) {
    const response = await fetch(baseUrl, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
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

    assert.match(calls[0].sql, /t\.subject ILIKE \$1/);
    assert.deepEqual(calls[0].values, ['Mathematics']);
});

test('class-level filter is parameterized', async () => {
    await queryGraphql('{ tutors(classLevel: "Class 10") { total } }');

    assert.match(calls[0].sql, /t\.class_level ILIKE \$1/);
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

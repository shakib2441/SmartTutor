const assert = require('node:assert/strict');
const test = require('node:test');
const {
    createUsernameAvailabilityHandler,
    isValidUsername,
    normalizeUsername,
    registrationConflictMessage,
} = require('../auth-username');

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

test('normalizes and validates usernames using registration rules', () => {
    assert.equal(normalizeUsername('  Student_1  '), 'Student_1');
    assert.equal(isValidUsername('Abcd'), true);
    assert.equal(isValidUsername('Student_1'), true);
    assert.equal(isValidUsername('a'.repeat(20)), true);
    assert.equal(isValidUsername(''), false);
    assert.equal(isValidUsername('abc'), false);
    assert.equal(isValidUsername('1student'), false);
    assert.equal(isValidUsername('student-name'), false);
    assert.equal(isValidUsername('a'.repeat(21)), false);
});

test('availability query checks case-insensitive duplicates with parameters', async () => {
    const calls = [];
    const usernames = ['Student_1'];
    const pool = {
        async query(sql, values) {
            calls.push({ sql, values });
            const taken = usernames.some(
                (username) => username.toLowerCase() === values[0].toLowerCase()
            );
            return { rows: [{ taken }] };
        },
    };
    const handler = createUsernameAvailabilityHandler(pool);

    const availableResponse = response();
    await handler({ query: { username: '  New_User  ' } }, availableResponse);
    assert.equal(availableResponse.body.available, true);

    const takenResponse = response();
    await handler({ query: { username: 'sTUDENT_1' } }, takenResponse);
    assert.equal(takenResponse.body.available, false);

    assert.deepEqual(calls.map((call) => call.values), [
        ['New_User'],
        ['sTUDENT_1'],
    ]);
    assert.match(calls[0].sql, /LOWER\(username\) = LOWER\(\$1\)/);
});

test('invalid usernames return 400 without querying the database', async () => {
    let queries = 0;
    const handler = createUsernameAvailabilityHandler({
        async query() {
            queries++;
            return { rows: [{ taken: false }] };
        },
    });

    for (const username of ['', 'abc', 'a'.repeat(21), '1student', 'bad-name']) {
        const res = response();
        await handler({ query: { username } }, res);
        assert.equal(res.statusCode, 400);
        assert.equal(res.body.available, false);
    }

    assert.equal(queries, 0);
});

test('availability reports database errors as unavailable server failures', async () => {
    const handler = createUsernameAvailabilityHandler({
        async query() {
            throw new Error('database unavailable');
        },
    });
    const res = response();
    const originalError = console.error;
    console.error = () => {};
    try {
        await handler({ query: { username: 'Student_1' } }, res);
    } finally {
        console.error = originalError;
    }

    assert.equal(res.statusCode, 500);
    assert.equal(res.body.available, false);
});

test('registration maps PostgreSQL username uniqueness conflicts to a clear 409', () => {
    assert.equal(
        registrationConflictMessage({
            code: '23505',
            constraint: 'users_username_unique',
        }),
        'This username is already in use. Please choose another.'
    );
    assert.equal(
        registrationConflictMessage({
            code: '23505',
            constraint: 'users_email_unique',
        }),
        'This email is already registered.'
    );
    assert.equal(
        registrationConflictMessage({
            code: '23505',
            constraint: 'users_phone_unique',
        }),
        'This phone number is already registered.'
    );
    assert.equal(registrationConflictMessage({ code: '08006' }), null);
});

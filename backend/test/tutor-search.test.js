const assert = require('node:assert/strict');
const test = require('node:test');
const { createTutorSearchHandler } = require('../tutor-search');

async function runSearch(query = {}, { total = 0, tutors = [] } = {}) {
    const calls = [];
    const handler = createTutorSearchHandler({
        async query(sql, values) {
            calls.push({ sql, values });
            return calls.length === 1
                ? { rows: [{ total }] }
                : { rows: tutors };
        },
    });
    const res = {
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

    await handler({ query }, res);
    return { calls, res };
}

test('applies fee, rating, availability, and existing filters consistently to count and data', async () => {
    const { calls, res } = await runSearch(
        {
            class_level: 'Class 10',
            subject: 'Physics',
            location: 'GEC',
            min_fee: '2000',
            max_fee: '5000',
            min_rating: '4',
            mode: 'online',
            available_only: 'false',
            page: '2',
            limit: '5',
        },
        { total: 11 }
    );

    assert.equal(res.statusCode, 200);
    assert.equal(res.body.pagination.total, 11);
    assert.equal(res.body.pagination.totalPages, 3);
    assert.equal(res.body.pagination.page, 2);
    assert.equal(res.body.filters.available_only, false);
    assert.match(calls[0].sql, /t\.monthly_fee >= \$4/);
    assert.match(calls[0].sql, /t\.monthly_fee <= \$5/);
    assert.match(calls[0].sql, /t\.rating >= \$6/);
    assert.match(calls[0].sql, /string_to_array\(t\.class_level, ','\)/);
    assert.match(calls[0].sql, /string_to_array\(t\.subject, ','\)/);
    assert.match(calls[0].sql, /LOWER\(TRIM\(u\.teaching_mode\)\) = ANY\(\$7::text\[\]\)/);
    assert.doesNotMatch(calls[0].sql, /t\.is_available/);
    assert.equal(calls[1].sql.includes(calls[0].sql.split('WHERE ')[1]), true);
    assert.match(calls[1].sql, /t\.bio/);
    assert.deepEqual(calls[0].values, [
        'Class 10',
        'Physics',
        'GEC',
        2000,
        5000,
        4,
        ['online', 'both'],
    ]);
    assert.deepEqual(calls[1].values, [...calls[0].values, 5, 5]);
});

test('defaults to available tutors and preserves stable rating order', async () => {
    const { calls, res } = await runSearch();

    assert.equal(res.statusCode, 200);
    assert.equal(res.body.filters.available_only, true);
    assert.match(calls[0].sql, /t\.is_available = TRUE/);
    assert.deepEqual(calls[0].values, []);
    assert.match(calls[1].sql, /ORDER BY t\.rating DESC, t\.id ASC/);
});

test('allows every supported sort using only fixed SQL expressions', async (t) => {
    const sorts = new Map([
        ['rating_desc', /ORDER BY t\.rating DESC, t\.id ASC/],
        ['fee_asc', /ORDER BY t\.monthly_fee ASC, t\.id ASC/],
        ['fee_desc', /ORDER BY t\.monthly_fee DESC, t\.id ASC/],
        ['newest', /ORDER BY t\.created_at DESC NULLS LAST, t\.id ASC/],
    ]);

    for (const [sort, expectedOrder] of sorts) {
        await t.test(sort, async () => {
            const { calls, res } = await runSearch({ sort });
            assert.equal(res.statusCode, 200);
            assert.match(calls[1].sql, expectedOrder);
            assert.match(calls[0].sql, /t\.is_available = TRUE/);
            assert.deepEqual(calls[0].values, []);
        });
    }
});

test('rejects invalid filters, sort names, and unsafe pagination before querying', async (t) => {
    const invalidQueries = [
        { min_fee: '-1' },
        { max_fee: 'not-a-number' },
        { min_fee: '5000', max_fee: '4000' },
        { min_rating: '5.1' },
        { available_only: 'yes' },
        { sort: 'rating DESC; DROP TABLE tutors' },
        { page: '1.5' },
        { limit: '51' },
        { class_level: ['Class 9', 'Class 10'] },
        { subject: '' },
        { location: '  ' },
        { page: '999999999999999999999999' },
    ];

    for (const query of invalidQueries) {
        await t.test(JSON.stringify(query), async () => {
            const { calls, res } = await runSearch(query);
            assert.equal(res.statusCode, 400);
            assert.equal(calls.length, 0);
            assert.equal(res.body.success, false);
        });
    }
});

test('reports database failures explicitly', async () => {
    const handler = createTutorSearchHandler({
        async query() {
            throw new Error('database unavailable');
        },
    });
    const res = {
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

    await handler({ query: {} }, res);
    assert.equal(res.statusCode, 500);
    assert.equal(res.body.success, false);
});

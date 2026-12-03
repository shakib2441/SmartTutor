const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const test = require('node:test');
const express = require('express');
const jwt = require('jsonwebtoken');
const { requireAuth } = require('../auth');
const {
    configuredTimeout,
    createTutorAssistantHandler,
} = require('../tutor-assistant');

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

function fakeOllama(contents, onRequest = () => {}) {
    let index = 0;
    return async (url, options) => {
        onRequest(url, options);
        const content = contents[index++];
        return {
            ok: true,
            async json() {
                return { message: { content } };
            },
        };
    };
}

function assistantOutput(overrides = {}) {
    return JSON.stringify({
        is_tutor_search: false,
        class_level: null,
        subject: null,
        location: null,
        min_monthly_fee: null,
        max_monthly_fee: null,
        monthly_budget_compatible: true,
        capability_topic: 'unknown',
        draft_answer: 'I can help with verified SmartTutor information.',
        ...overrides,
    });
}

async function searchAssistantFilters(filters, message, { total = 0, tutors = [] } = {}) {
    const queryCalls = [];
    const pool = {
        async query(sql, values) {
            queryCalls.push({ sql, values });
            return /SELECT COUNT\(\*\)::int AS total/.test(sql)
                ? { rows: [{ total }] }
                : { rows: tutors };
        },
    };
    const handler = createTutorAssistantHandler(pool, {
        fetchImpl: fakeOllama([
            assistantOutput({
                is_tutor_search: true,
                monthly_budget_compatible: true,
                capability_topic: 'tutor_discovery',
                ...filters,
            }),
        ]),
    });
    const res = response();

    await handler({ body: { message } }, res);

    return { queryCalls, res };
}

test('configures a 120-second default and accepts timeout values through the maximum', () => {
    assert.equal(configuredTimeout(undefined), 120000);
    assert.equal(configuredTimeout('1000'), 1000);
    assert.equal(configuredTimeout('60000'), 60000);
    assert.equal(configuredTimeout('120000'), 120000);
});

test('uses the 120-second default for invalid timeout values', () => {
    for (const value of ['999', '120001', '1.5', 'not-a-number']) {
        assert.equal(configuredTimeout(value), 120000);
    }
});

test('uses the configured timeout for its single Ollama call', async (t) => {
    const timeouts = [];
    t.mock.method(global, 'setTimeout', (_callback, timeout) => {
        timeouts.push(timeout);
        return timeouts.length;
    });
    t.mock.method(global, 'clearTimeout', () => {});
    const handler = createTutorAssistantHandler(
        { async query() { throw new Error('No lookup expected'); } },
        {
            timeoutMs: 1250,
            fetchImpl: fakeOllama([
                assistantOutput({ capability_topic: 'overview' }),
            ]),
        }
    );
    const res = response();

    await handler({ body: { message: 'Hello' } }, res);

    assert.equal(res.statusCode, 200);
    assert.deepEqual(timeouts, [1250]);
});

test('makes one JSON-only Ollama request and answers unknown English topics honestly', async () => {
    const requests = [];
    const handler = createTutorAssistantHandler(
        { async query() { throw new Error('No lookup expected'); } },
        {
            baseUrl: 'http://127.0.0.1:11435',
            model: 'test-model',
            fetchImpl: fakeOllama(
                [
                    assistantOutput({
                        draft_answer: 'SmartTutor offers invented payment features.',
                    }),
                ],
                (url, options) => requests.push({
                    url: url.toString(),
                    body: JSON.parse(options.body),
                })
            ),
        }
    );
    const res = response();

    await handler({ body: { message: 'Does SmartTutor offer payments?' } }, res);

    assert.equal(res.statusCode, 200);
    assert.equal(res.body.success, true);
    assert.equal(
        res.body.answer,
        'I don’t have verified information about that SmartTutor capability.'
    );
    assert.deepEqual(res.body.tutors, []);
    assert.equal(res.body.search, null);
    assert.equal(requests.length, 1);
    assert.equal(requests[0].url, 'http://127.0.0.1:11435/api/chat');
    assert.equal(requests[0].body.model, 'test-model');
    assert.equal(requests[0].body.think, false);
    assert.equal(Object.hasOwn(requests[0].body, 'format'), false);
    const systemPrompt = requests[0].body.messages[0].content;
    assert.match(
        systemPrompt,
        /Return exactly one valid JSON object with exactly these nine required keys and types/
    );
    for (const field of [
        '"is_tutor_search": boolean',
        '"class_level": string or null',
        '"subject": string or null',
        '"location": string or null',
        '"min_monthly_fee": number or null',
        '"max_monthly_fee": number or null',
        '"monthly_budget_compatible": boolean',
        '"capability_topic": one of overview, tutor_discovery, ratings_comments, notifications, booking_workflow, unknown',
        '"draft_answer": string',
    ]) {
        assert.ok(systemPrompt.includes(field), `prompt must include ${field}`);
    }
    assert.match(systemPrompt, /no extra keys, Markdown, code fences, or explanatory text/);
    assert.match(
        systemPrompt,
        /"within".*"up to".*"at most".*"এর মধ্যে".*"সর্বোচ্চ".*maximum only/
    );
    assert.match(
        systemPrompt,
        /"at least".*"minimum".*"কমপক্ষে".*"সর্বনিম্ন".*minimum only/
    );
    assert.match(
        systemPrompt,
        /both fee bounds only for an explicitly stated range; never copy a single amount into both fields/
    );
    assert.equal(
        requests[0].body.messages[1].content,
        'Does SmartTutor offer payments?'
    );
    assert.doesNotMatch(res.body.answer, /invented payment/i);
});

test('answers verified non-search questions from a fixed capability list', async () => {
    const requests = [];
    const handler = createTutorAssistantHandler(
        { async query() { throw new Error('No lookup expected'); } },
        {
            fetchImpl: fakeOllama(
                [
                    assistantOutput({
                        capability_topic: 'overview',
                        draft_answer: 'SmartTutor guarantees made-up tutor ratings.',
                    }),
                ],
                (_url, options) => requests.push(JSON.parse(options.body))
            ),
        }
    );
    const res = response();

    await handler({ body: { message: 'What can SmartTutor do?' } }, res);

    assert.equal(res.statusCode, 200);
    assert.equal(requests.length, 1);
    assert.equal(requests[0].model, 'qwen3.5:4b');
    assert.equal(requests[0].think, false);
    assert.equal(Object.hasOwn(requests[0], 'format'), false);
    assert.equal(requests[0].options.num_predict, 256);
    assert.match(res.body.answer, /tutor discovery/i);
    assert.match(res.body.answer, /ratings and comments/i);
    assert.match(res.body.answer, /notifications/i);
    assert.doesNotMatch(res.body.answer, /made-up|guarantees/i);
});

test('normalizes each verified Bengali tutor filter alias before searching', async (t) => {
    const aliases = [
        ['class_level', 'নবম শ্রেণি', 'Class 9'],
        ['subject', 'গণিত', 'Mathematics'],
        ['location', 'চট্টগ্রামের চকবাজার', 'Chawkbazar'],
    ];

    for (const [field, alias, canonical] of aliases) {
        await t.test(`${field} alias`, async () => {
            const { queryCalls, res } = await searchAssistantFilters(
                { [field]: alias },
                'Find a tutor'
            );

            assert.deepEqual(queryCalls[0].values, [canonical]);
            assert.equal(res.body.search.filters[field], canonical);
        });
    }
});

test('normalizes whitespace and case for known aliases', async () => {
    const { queryCalls, res } = await searchAssistantFilters(
        {
            class_level: '  নবম    শ্রেণি  ',
            subject: 'mAtHeMaTiCs',
            location: ' CHAWKBAZAR ',
        },
        'Find a tutor'
    );

    assert.deepEqual(queryCalls[0].values, [
        'Class 9',
        'Mathematics',
        'Chawkbazar',
    ]);
    assert.deepEqual(res.body.search.filters, {
        class_level: 'Class 9',
        subject: 'Mathematics',
        location: 'Chawkbazar',
        min_fee: null,
        max_fee: null,
        min_rating: null,
        sort: 'rating_desc',
        mode: null,
        available_only: true,
    });
});

test('preserves unknown tutor filter values', async () => {
    const filters = {
        class_level: 'Grade Twelve',
        subject: 'Applied Literature',
        location: 'Unknown Ward',
    };
    const { queryCalls, res } = await searchAssistantFilters(
        filters,
        'Find a tutor'
    );

    assert.deepEqual(queryCalls[0].values, [
        'Grade Twelve',
        'Applied Literature',
        'Unknown Ward',
    ]);
    assert.equal(res.body.search.filters.class_level, filters.class_level);
    assert.equal(res.body.search.filters.subject, filters.subject);
    assert.equal(res.body.search.filters.location, filters.location);
});

test('maps the complete Bengali search to the same canonical filters as English', async () => {
    const tutors = [
        {
            id: 31,
            name: 'Database Tutor One',
            class_level: 'Class 9',
            subject: 'Mathematics',
            location: 'Chawkbazar',
            monthly_fee: '3500.00',
            is_available: true,
        },
        {
            id: 32,
            name: 'Database Tutor Two',
            class_level: 'Class 9',
            subject: 'Mathematics',
            location: 'Chawkbazar',
            monthly_fee: '4000.00',
            is_available: true,
        },
    ];
    const bangla = await searchAssistantFilters(
        {
            class_level: 'নবম শ্রেণি',
            subject: 'গণিত',
            location: 'চট্টগ্রামের চকবাজার',
            max_monthly_fee: 4000,
        },
        'আমি চট্টগ্রামের চকবাজারে নবম শ্রেণির গণিতের জন্য মাসিক ৪০০০ টাকার মধ্যে একজন টিউটর খুঁজছি।',
        { total: 2, tutors }
    );
    const english = await searchAssistantFilters(
        {
            class_level: 'Class 9',
            subject: 'Mathematics',
            location: 'Chawkbazar',
            max_monthly_fee: 4000,
        },
        'Find a Class 9 Mathematics tutor in Chawkbazar for up to BDT 4000 per month.',
        { total: 2, tutors }
    );

    assert.deepEqual(bangla.queryCalls[0].values, [
        'Class 9',
        'Mathematics',
        'Chawkbazar',
        4000,
    ]);
    assert.deepEqual(
        bangla.res.body.search.filters,
        english.res.body.search.filters
    );
    assert.equal(bangla.res.body.search.pagination.total, 2);
    assert.equal(bangla.res.body.tutors.length, 2);
    assert.match(bangla.res.body.answer, /2 জন টিউটর পাওয়া গেছে/);
});

test('corrects mirrored bounds only for clear upper-budget requests', async (t) => {
    const cases = [
        {
            name: 'Bengali within-budget request',
            message: '৪০০০ টাকার মধ্যে একজন টিউটর খুঁজছি',
            min_monthly_fee: 4000,
            max_monthly_fee: 4000,
            expectedMin: null,
            expectedMax: 4000,
        },
        {
            name: 'English within-budget request',
            message: 'Find a tutor within 4000',
            min_monthly_fee: 4000,
            max_monthly_fee: 4000,
            expectedMin: null,
            expectedMax: 4000,
        },
        {
            name: 'explicit fee range',
            message: 'Find a tutor between BDT 3000 and BDT 4000',
            min_monthly_fee: 3000,
            max_monthly_fee: 4000,
            expectedMin: 3000,
            expectedMax: 4000,
        },
        {
            name: 'Bengali lower-bound-only request',
            message: 'কমপক্ষে ৪০০০ টাকা ফি',
            min_monthly_fee: 4000,
            max_monthly_fee: null,
            expectedMin: 4000,
            expectedMax: null,
        },
        {
            name: 'ambiguous budget wording',
            message: 'My budget is around 4000',
            min_monthly_fee: 4000,
            max_monthly_fee: 4000,
            expectedMin: 4000,
            expectedMax: 4000,
        },
    ];

    for (const {
        name,
        message,
        min_monthly_fee,
        max_monthly_fee,
        expectedMin,
        expectedMax,
    } of cases) {
        await t.test(name, async () => {
            const { res } = await searchAssistantFilters(
                { min_monthly_fee, max_monthly_fee },
                message
            );

            assert.equal(res.statusCode, 200);
            assert.equal(res.body.search.filters.min_fee, expectedMin);
            assert.equal(res.body.search.filters.max_fee, expectedMax);
        });
    }
});

test('uses one Ollama request and database results for Bangla tutor searches', async () => {
    const tutor = {
        id: 71,
        name: 'Database Tutor',
        subject: 'Mathematics',
        class_level: 'HSC',
        location: 'Agrabad',
        monthly_fee: '4500.00',
        rating: '4.8',
        is_available: true,
        education: null,
        experience_years: 4,
        intro_video_url: null,
        profile_image_key: null,
        latitude: null,
        longitude: null,
        teaching_mode: 'both',
        review_count: 2,
    };
    const queries = [];
    const pool = {
        async query(sql, values) {
            queries.push({ sql, values });
            return /SELECT COUNT\(\*\)::int AS total/.test(sql)
                ? { rows: [{ total: 1 }] }
                : { rows: [tutor] };
        },
    };
    const ollamaRequests = [];
    const handler = createTutorAssistantHandler(pool, {
        fetchImpl: fakeOllama(
            [
                assistantOutput({
                    is_tutor_search: true,
                    class_level: 'HSC',
                    subject: 'Mathematics',
                    location: 'Agrabad',
                    max_monthly_fee: 5000,
                    capability_topic: 'tutor_discovery',
                    draft_answer:
                        'Fake Tutor charges ৳1, has 5 stars, and lives in Fake City.',
                }),
            ],
            (url, options) => ollamaRequests.push(JSON.parse(options.body))
        ),
    });
    const message = 'আগ্রাবাদে ৫০০০ টাকার মধ্যে HSC গণিত শিক্ষক খুঁজছি';
    const res = response();

    await handler({ body: { message } }, res);

    assert.equal(res.statusCode, 200);
    assert.equal(ollamaRequests.length, 1);
    assert.equal(ollamaRequests[0].messages[1].content, message);
    assert.equal(ollamaRequests[0].think, false);
    assert.equal(Object.hasOwn(ollamaRequests[0], 'format'), false);
    assert.deepEqual(queries[0].values, [
        'HSC',
        'Mathematics',
        'Agrabad',
        5000,
    ]);
    assert.match(res.body.answer, /HSC/);
    assert.match(res.body.answer, /Mathematics/);
    assert.match(res.body.answer, /Agrabad/);
    assert.match(res.body.answer, /5000/);
    assert.match(res.body.answer, /1 জন টিউটর পাওয়া গেছে/);
    assert.match(res.body.answer, /নিচের টিউটর কার্ডগুলো দেখুন/);
    assert.deepEqual(res.body.tutors, [tutor]);
    assert.equal(res.body.search.pagination.total, 1);
    assert.equal(res.body.search.pagination.page, 1);
    assert.equal(res.body.search.pagination.limit, 3);
    assert.equal(res.body.search.filters.sort, 'rating_desc');
    assert.equal(res.body.search.filters.available_only, true);
    assert.deepEqual(Object.keys(res.body), [
        'success',
        'answer',
        'tutors',
        'search',
    ]);
    assert.doesNotMatch(res.body.answer, /Fake Tutor|Fake City|৳1|5 stars/);
    assert.equal(JSON.stringify(res.body.tutors), JSON.stringify([tutor]));
});

test('uses one Ollama request for English tutor searches', async () => {
    let queries = 0;
    const tutor = {
        id: 8,
        name: 'Verified Tutor',
        subject: 'Physics',
        class_level: 'HSC',
        location: 'Khulshi',
        monthly_fee: '6000',
        rating: '4.9',
        is_available: true,
    };
    const pool = {
        async query(sql) {
            queries++;
            return /SELECT COUNT\(\*\)::int AS total/.test(sql)
                ? { rows: [{ total: 1 }] }
                : { rows: [tutor] };
        },
    };
    let ollamaCalls = 0;
    const handler = createTutorAssistantHandler(pool, {
        fetchImpl: fakeOllama(
            [
                assistantOutput({
                    is_tutor_search: true,
                    class_level: 'HSC',
                    subject: 'Physics',
                    location: 'Khulshi',
                    min_monthly_fee: 4000,
                    max_monthly_fee: 7000,
                    capability_topic: 'tutor_discovery',
                }),
            ],
            () => { ollamaCalls++; }
        ),
    });
    const res = response();

    await handler(
        { body: { message: 'Find an HSC Physics tutor in Khulshi, 4000–7000 per month' } },
        res
    );

    assert.equal(res.statusCode, 200);
    assert.equal(ollamaCalls, 1);
    assert.equal(queries, 2);
    assert.deepEqual(res.body.tutors, [tutor]);
    assert.match(res.body.answer, /class: HSC/);
    assert.match(res.body.answer, /subject: Physics/);
    assert.match(res.body.answer, /location: Khulshi/);
    assert.match(res.body.answer, /monthly fee BDT 4000–7000/);
    assert.match(res.body.answer, /Found 1 matching tutor/);
});

test('reports zero tutor matches deterministically', async () => {
    const handler = createTutorAssistantHandler(
        {
            async query(sql) {
                return /SELECT COUNT\(\*\)::int AS total/.test(sql)
                    ? { rows: [{ total: 0 }] }
                    : { rows: [] };
            },
        },
        {
            fetchImpl: fakeOllama([
                assistantOutput({
                    is_tutor_search: true,
                    subject: 'Biology',
                    capability_topic: 'tutor_discovery',
                    draft_answer: 'I found Fake Tutor with a fake 5-star rating.',
                }),
            ]),
        }
    );
    const res = response();

    await handler({ body: { message: 'Find a Biology tutor' } }, res);

    assert.equal(res.statusCode, 200);
    assert.equal(res.body.success, true);
    assert.match(res.body.answer, /No tutors matched/);
    assert.match(res.body.answer, /subject: Biology/);
    assert.deepEqual(res.body.tutors, []);
    assert.equal(res.body.search.pagination.total, 0);
    assert.doesNotMatch(res.body.answer, /Fake Tutor|5-star/);
});

test('does not search when a tutor budget is hourly, daily, or weekly', async (t) => {
    for (const period of ['hour', 'day', 'week']) {
        await t.test(period, async () => {
            let queries = 0;
            let ollamaCalls = 0;
            const handler = createTutorAssistantHandler(
                { async query() { queries++; return { rows: [] }; } },
                {
                    fetchImpl: fakeOllama(
                        [
                            assistantOutput({
                                is_tutor_search: true,
                                subject: 'Physics',
                                monthly_budget_compatible: false,
                            }),
                        ],
                        () => { ollamaCalls++; }
                    ),
                }
            );
            const res = response();

            await handler(
                { body: { message: `Find Physics tutors under 500 per ${period}` } },
                res
            );

            assert.equal(res.statusCode, 200);
            assert.equal(ollamaCalls, 1);
            assert.equal(queries, 0);
            assert.deepEqual(res.body.tutors, []);
            assert.equal(res.body.search, null);
            assert.match(res.body.answer, /fees are monthly/i);
        });
    }
});

test('does not use incompatible budgets and answers in Bangla', async () => {
    let queries = 0;
    const handler = createTutorAssistantHandler(
        { async query() { queries++; return { rows: [] }; } },
        {
            fetchImpl: fakeOllama([
                assistantOutput({
                    is_tutor_search: true,
                    subject: 'Physics',
                    monthly_budget_compatible: false,
                }),
            ]),
        }
    );
    const res = response();

    await handler(
        { body: { message: 'প্রতি ঘণ্টায় ৫০০ টাকায় পদার্থবিজ্ঞানের শিক্ষক খুঁজছি' } },
        res
    );

    assert.equal(res.statusCode, 200);
    assert.equal(queries, 0);
    assert.deepEqual(res.body.tutors, []);
    assert.equal(res.body.search, null);
    assert.match(res.body.answer, /মাসিক হিসেবে/);
});

test('rejects malformed or invalid JSON output without searching', async (t) => {
    const valid = JSON.parse(assistantOutput({
        is_tutor_search: true,
        subject: 'Physics',
        capability_topic: 'tutor_discovery',
    }));
    const incomplete = { ...valid };
    delete incomplete.draft_answer;
    const rawOutputSentinel = 'UNSAFE_MODEL_OUTPUT_SENTINEL';
    const invalidOutputs = [
        '{not json',
        `{"is_tutor_search":true,"draft_answer":"${rawOutputSentinel}"`,
        `\`\`\`json\n${JSON.stringify({
            ...valid,
            draft_answer: rawOutputSentinel,
        })}\n\`\`\``,
        JSON.stringify({ ...valid, class_level: ['HSC'] }),
        JSON.stringify({ ...valid, min_monthly_fee: '5000' }),
        JSON.stringify({ ...valid, min_monthly_fee: -1 }),
        JSON.stringify({
            ...valid,
            min_monthly_fee: 6000,
            max_monthly_fee: 5000,
        }),
        JSON.stringify({ ...valid, monthly_budget_compatible: 'true' }),
        JSON.stringify({ ...valid, is_tutor_search: 'true' }),
        JSON.stringify({ ...valid, capability_topic: 'payment_support' }),
        JSON.stringify({ ...valid, unexpected: 'field' }),
        JSON.stringify({ ...valid, draft_answer: 'x'.repeat(601) }),
        JSON.stringify(incomplete),
    ];

    for (const [index, output] of invalidOutputs.entries()) {
        await t.test(`invalid result ${index + 1}`, async () => {
            let ollamaCalls = 0;
            let databaseCalls = 0;
            const handler = createTutorAssistantHandler(
                { async query() { databaseCalls++; return { rows: [] }; } },
                {
                    fetchImpl: fakeOllama([output], () => { ollamaCalls++; }),
                }
            );
            const res = response();

            await handler({ body: { message: 'Find a Physics tutor' } }, res);

            assert.equal(ollamaCalls, 1);
            assert.equal(databaseCalls, 0);
            assert.equal(res.statusCode, 503);
            assert.equal(res.body.code, 'ASSISTANT_UNAVAILABLE');
            assert.doesNotMatch(JSON.stringify(res.body), /UNSAFE_MODEL_OUTPUT_SENTINEL/);
        });
    }
});

test('rejects invalid messages before contacting Ollama', async (t) => {
    const invalidBodies = [
        null,
        [],
        {},
        { message: '' },
        { message: ['hello'] },
        { message: 'x'.repeat(1201) },
    ];

    for (const body of invalidBodies) {
        await t.test(JSON.stringify(body)?.slice(0, 60) ?? 'null', async () => {
            let calls = 0;
            const handler = createTutorAssistantHandler(
                { async query() { return { rows: [] }; } },
                { fetchImpl: async () => { calls++; } }
            );
            const res = response();
            await handler({ body }, res);
            assert.equal(res.statusCode, 400);
            assert.equal(res.body.success, false);
            assert.equal(calls, 0);
        });
    }
});

test('returns a safe unavailable response when Ollama cannot be reached', async () => {
    const handler = createTutorAssistantHandler(
        { async query() { return { rows: [] }; } },
        {
            fetchImpl: async () => {
                throw new Error('private endpoint and internal details');
            },
        }
    );
    const res = response();

    await handler({ body: { message: 'Hello' } }, res);

    assert.equal(res.statusCode, 503);
    assert.equal(res.body.code, 'ASSISTANT_UNAVAILABLE');
    assert.match(res.body.message, /temporarily unavailable/i);
    assert.doesNotMatch(JSON.stringify(res.body), /private endpoint|internal details/);
});

test('aborts an Ollama request that exceeds its configured timeout', async () => {
    const errors = [];
    const handler = createTutorAssistantHandler(
        { async query() { return { rows: [] }; } },
        {
            timeoutMs: 5,
            fetchImpl: (_url, { signal }) =>
                new Promise((resolve, reject) => {
                    signal.addEventListener('abort', () => {
                        const error = new Error('request aborted');
                        error.name = 'AbortError';
                        reject(error);
                    });
                }),
        }
    );
    const res = response();
    const originalConsoleError = console.error;
    console.error = (...args) => errors.push(args);

    try {
        await handler({ body: { message: 'Hello' } }, res);
    } finally {
        console.error = originalConsoleError;
    }

    assert.equal(res.statusCode, 503);
    assert.equal(res.body.code, 'ASSISTANT_UNAVAILABLE');
    assert.deepEqual(errors[0], [
        'Tutor assistant Ollama request failed:',
        'request timed out',
    ]);
});

test('logs a non-timeout AbortError as an abort without exposing error details', async (t) => {
    const errors = [];
    t.mock.method(console, 'error', (...args) => errors.push(args));
    const handler = createTutorAssistantHandler(
        { async query() { return { rows: [] }; } },
        {
            fetchImpl: async () => {
                const error = new Error('private request contents');
                error.name = 'AbortError';
                throw error;
            },
        }
    );
    const res = response();

    await handler({ body: { message: 'Hello' } }, res);

    assert.equal(res.statusCode, 503);
    assert.equal(res.body.code, 'ASSISTANT_UNAVAILABLE');
    assert.deepEqual(errors[0], [
        'Tutor assistant Ollama request failed:',
        'request aborted',
    ]);
    assert.doesNotMatch(JSON.stringify(errors), /private request contents/);
});

test('protects the assistant endpoint with JWT authentication', async (t) => {
    const previousSecret = process.env.JWT_SECRET;
    const secret = 'assistant-test-secret-with-at-least-32-characters';
    process.env.JWT_SECRET = secret;
    let ollamaCalls = 0;
    const app = express();
    app.use(express.json());
    app.post(
        '/api/assistant/chat',
        requireAuth,
        createTutorAssistantHandler(
            { async query() { throw new Error('No lookup expected'); } },
            {
                fetchImpl: fakeOllama(
                    [assistantOutput({ capability_topic: 'overview' })],
                    () => { ollamaCalls++; }
                ),
            }
        )
    );
    const server = createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    t.after(async () => {
        await new Promise((resolve) => server.close(resolve));
        if (previousSecret === undefined) delete process.env.JWT_SECRET;
        else process.env.JWT_SECRET = previousSecret;
    });

    const base = `http://127.0.0.1:${server.address().port}`;
    const unauthorized = await fetch(`${base}/api/assistant/chat`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ message: 'Hello' }),
    });
    assert.equal(unauthorized.status, 401);
    assert.equal(ollamaCalls, 0);

    const token = jwt.sign(
        { role: 'student' },
        secret,
        {
            subject: '48',
            issuer: 'smarttutor-api',
            audience: 'smarttutor-app',
            expiresIn: '1h',
        }
    );
    const authenticated = await fetch(`${base}/api/assistant/chat`, {
        method: 'POST',
        headers: {
            'content-type': 'application/json',
            authorization: `Bearer ${token}`,
        },
        body: JSON.stringify({ message: 'Hello' }),
    });
    assert.equal(authenticated.status, 200);
    assert.equal(ollamaCalls, 1);
});

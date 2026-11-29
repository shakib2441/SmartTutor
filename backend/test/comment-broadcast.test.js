const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { afterEach, beforeEach, test } = require('node:test');
const express = require('express');
const jwt = require('jsonwebtoken');
const { Server } = require('socket.io');
const { io: connectSocket } = require('socket.io-client');
const { attachRealtimeHandlers } = require('../realtime');
const { createTutorCommentPostHandler } = require('../tutor-comments');

const JWT_SECRET = 'test-jwt-secret-that-is-long-enough-for-tests';
const JWT_ISSUER = 'smarttutor-api';
const JWT_AUDIENCE = 'smarttutor-app';
const CREATED_AT = new Date('2026-01-02T03:04:05.000Z');

let app;
let httpServer;
let io;
let url;
let clients;
let insertFails;
let insertCompleted;
let insertCount;
let broadcasts;

beforeEach(async () => {
    clients = [];
    insertFails = false;
    insertCompleted = false;
    insertCount = 0;
    broadcasts = [];

    app = express();
    app.use(express.json());
    httpServer = createServer(app);
    io = new Server(httpServer);
    app.set('io', io);

    const pool = {
        async query(sql, values) {
            if (sql === 'SELECT id FROM tutors WHERE id = $1') {
                return {
                    rows: [7, 8].includes(values[0]) ? [{ id: values[0] }] : [],
                };
            }

            if (sql.startsWith('INSERT INTO tutor_comments')) {
                insertCount += 1;
                if (insertFails) {
                    throw new Error('mock insert failure');
                }

                insertCompleted = true;
                return {
                    rows: [{
                        id: '321',
                        text: values[2],
                        createdAt: CREATED_AT,
                    }],
                };
            }

            if (sql === 'SELECT full_name FROM users WHERE id = $1') {
                return { rows: [{ full_name: 'Samira Ahmed' }] };
            }

            throw new Error(`Unexpected SQL in mock: ${sql}`);
        },
    };

    const originalTo = io.to.bind(io);
    io.to = (room) => {
        const operator = originalTo(room);
        const originalEmit = operator.emit.bind(operator);
        operator.emit = (eventName, payload, ...args) => {
            if (eventName === 'comment:created') {
                broadcasts.push({
                    room,
                    payload,
                    insertCompleted,
                });
            }
            return originalEmit(eventName, payload, ...args);
        };
        return operator;
    };

    app.post(
        '/api/tutors/:id/comments',
        (req, res, next) => {
            req.auth = { sub: '42' };
            next();
        },
        createTutorCommentPostHandler(pool)
    );
    attachRealtimeHandlers(io, pool, JWT_SECRET);

    await new Promise((resolve, reject) => {
        httpServer.once('error', reject);
        httpServer.listen(0, '127.0.0.1', resolve);
    });
    url = `http://127.0.0.1:${httpServer.address().port}`;
});

afterEach(async () => {
    for (const client of clients) {
        client.disconnect();
    }

    await new Promise((resolve) => io.close(resolve));
});

test('creates a comment and broadcasts once to its tutor room', async () => {
    const tutorClient = await connectToTutor(7);
    const otherTutorClient = await connectToTutor(8);
    const tutorEvents = [];
    const otherTutorEvents = [];
    tutorClient.on('comment:created', (payload) => tutorEvents.push(payload));
    otherTutorClient.on(
        'comment:created',
        (payload) => otherTutorEvents.push(payload)
    );

    const firstTutorEvent = waitForEvent(tutorClient, 'comment:created');
    const response = await postComment(7, 'Helpful explanation');
    await firstTutorEvent;
    await new Promise((resolve) => setTimeout(resolve, 20));

    const expectedComment = {
        id: '321',
        text: 'Helpful explanation',
        createdAt: CREATED_AT.toISOString(),
        author: 'Samira Ahmed',
        likes: 0,
        dislikes: 0,
        mine: null,
    };

    assert.equal(response.status, 201);
    assert.deepEqual(response.body, {
        success: true,
        comment: expectedComment,
    });
    assert.deepEqual(tutorEvents, [{ ...expectedComment, tutorId: 7 }]);
    assert.deepEqual(otherTutorEvents, []);
    assert.equal(broadcasts.length, 1);
    assert.equal(broadcasts[0].room, 'tutor:7');
    assert.equal(broadcasts[0].insertCompleted, true);
    assert.deepEqual(broadcasts[0].payload, {
        ...expectedComment,
        createdAt: CREATED_AT,
        tutorId: 7,
    });
});

test('does not broadcast when the comment insert fails', async () => {
    const tutorClient = await connectToTutor(7);
    const tutorEvents = [];
    tutorClient.on('comment:created', (payload) => tutorEvents.push(payload));
    insertFails = true;

    const response = await postComment(7, 'This insert fails');

    assert.equal(response.status, 500);
    assert.deepEqual(response.body, {
        success: false,
        message: 'Failed to add comment',
    });
    assert.equal(insertCount, 1);
    assert.deepEqual(broadcasts, []);
    assert.deepEqual(tutorEvents, []);
});

test('does not insert or broadcast invalid comment input', async () => {
    const tutorClient = await connectToTutor(7);
    const tutorEvents = [];
    tutorClient.on('comment:created', (payload) => tutorEvents.push(payload));

    const response = await postComment(7, '   ');

    assert.equal(response.status, 400);
    assert.deepEqual(response.body, {
        success: false,
        message: 'Comment must contain 1 to 1000 characters',
    });
    assert.equal(insertCount, 0);
    assert.deepEqual(broadcasts, []);
    assert.deepEqual(tutorEvents, []);
});

async function connectToTutor(tutorId) {
    const client = connectSocket(url, {
        auth: { token: createToken('42') },
        forceNew: true,
        reconnection: false,
        transports: ['websocket'],
    });
    clients.push(client);

    await new Promise((resolve, reject) => {
        client.once('connect', resolve);
        client.once('connect_error', reject);
    });

    const joinResponse = await new Promise((resolve, reject) => {
        client.timeout(2000).emit('tutor:join', tutorId, (error, response) => {
            if (error) {
                reject(error);
                return;
            }
            resolve(response);
        });
    });
    assert.deepEqual(joinResponse, { success: true });

    return client;
}

async function postComment(tutorId, text) {
    const response = await fetch(`${url}/api/tutors/${tutorId}/comments`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ text }),
    });

    return {
        status: response.status,
        body: await response.json(),
    };
}

function createToken(subject) {
    return jwt.sign(
        {},
        JWT_SECRET,
        {
            subject,
            expiresIn: '1h',
            issuer: JWT_ISSUER,
            audience: JWT_AUDIENCE,
        }
    );
}

function waitForEvent(client, eventName) {
    return new Promise((resolve, reject) => {
        const timeout = setTimeout(() => {
            client.off(eventName, onEvent);
            reject(new Error(`Timed out waiting for ${eventName}`));
        }, 2000);
        const onEvent = (payload) => {
            clearTimeout(timeout);
            resolve(payload);
        };
        client.once(eventName, onEvent);
    });
}

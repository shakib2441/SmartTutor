const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { afterEach, beforeEach, test } = require('node:test');
const express = require('express');
const jwt = require('jsonwebtoken');
const { Server } = require('socket.io');
const { io: connectSocket } = require('socket.io-client');
const { attachRealtimeHandlers } = require('../realtime');
const { createCommentReactionHandler } = require('../comment-reactions');

const JWT_SECRET = 'test-jwt-secret-that-is-long-enough-for-tests';
const JWT_ISSUER = 'smarttutor-api';
const JWT_AUDIENCE = 'smarttutor-app';
const CREATED_AT = new Date('2026-01-02T03:04:05.000Z');

let app;
let httpServer;
let io;
let url;
let clients;
let reactions;
let transactionReactions;
let inTransaction;
let failWrites;
let broadcasts;

beforeEach(async () => {
    clients = [];
    reactions = new Map();
    transactionReactions = null;
    inTransaction = false;
    failWrites = false;
    broadcasts = [];

    app = express();
    app.use(express.json());
    httpServer = createServer(app);
    io = new Server(httpServer);
    app.set('io', io);

    const pool = {
        async query(sql, values) {
            assert.equal(sql, 'SELECT id FROM tutors WHERE id = $1');
            return { rows: [7, 8].includes(values[0]) ? [{ id: values[0] }] : [] };
        },
        async connect() {
            return {
                async query(sql, values = []) {
                    if (sql === 'BEGIN') {
                        inTransaction = true;
                        transactionReactions = new Map(reactions);
                        return { rows: [] };
                    }
                    if (sql === 'COMMIT') {
                        reactions = transactionReactions;
                        transactionReactions = null;
                        inTransaction = false;
                        return { rows: [] };
                    }
                    if (sql === 'ROLLBACK') {
                        transactionReactions = null;
                        inTransaction = false;
                        return { rows: [] };
                    }
                    if (sql.includes('FROM tutor_comments') && sql.includes('FOR UPDATE')) {
                        return { rows: [{ id: 321, tutor_id: 7 }] };
                    }
                    if (sql.includes('SELECT reaction_type') && sql.includes('FROM comment_reactions')) {
                        const value = transactionReactions.get(reactionKey(values[0], values[1]));
                        return { rows: value ? [{ reaction_type: value }] : [] };
                    }
                    if (sql.includes('DELETE FROM comment_reactions')) {
                        transactionReactions.delete(reactionKey(values[0], values[1]));
                        return { rows: [] };
                    }
                    if (sql.includes('INSERT INTO comment_reactions')) {
                        if (failWrites) throw new Error('mock reaction write failure');
                        transactionReactions.set(
                            reactionKey(values[0], values[1]),
                            values[2]
                        );
                        return { rows: [] };
                    }
                    if (sql.includes('COUNT(r.id) FILTER')) {
                        const commentReactions = [...transactionReactions.entries()]
                            .filter(([key]) => key.startsWith('321:'))
                            .map(([, value]) => value);
                        const mine = transactionReactions.get(
                            reactionKey(values[0], values[1])
                        ) ?? null;
                        return {
                            rows: [{
                                id: '321',
                                author: 'Comment Author',
                                text: 'A tutor comment',
                                createdAt: CREATED_AT,
                                likes: commentReactions.filter((value) => value === 'like').length,
                                dislikes: commentReactions.filter((value) => value === 'dislike').length,
                                mine,
                            }],
                        };
                    }
                    throw new Error(`Unexpected SQL in mock: ${sql}`);
                },
                release() {},
            };
        },
    };

    const originalTo = io.to.bind(io);
    io.to = (room) => {
        const operator = originalTo(room);
        const originalEmit = operator.emit.bind(operator);
        operator.emit = (eventName, payload, ...args) => {
            if (eventName === 'comment:reaction_updated') {
                broadcasts.push({ room, payload, committed: !inTransaction });
            }
            return originalEmit(eventName, payload, ...args);
        };
        return operator;
    };

    app.post(
        '/api/comments/:id/reaction',
        (req, res, next) => {
            req.auth = { sub: req.get('x-test-user') ?? '42' };
            next();
        },
        createCommentReactionHandler(pool)
    );
    attachRealtimeHandlers(io, pool, JWT_SECRET);

    await new Promise((resolve, reject) => {
        httpServer.once('error', reject);
        httpServer.listen(0, '127.0.0.1', resolve);
    });
    url = `http://127.0.0.1:${httpServer.address().port}`;
});

afterEach(async () => {
    for (const client of clients) client.disconnect();
    await new Promise((resolve) => io.close(resolve));
});

test('like creates a reaction and broadcasts committed counts only to its tutor room', async () => {
    const tutorClient = await connectToTutor(7);
    const otherTutorClient = await connectToTutor(8);
    const tutorEvent = waitForEvent(tutorClient, 'comment:reaction_updated');
    const otherTutorEvents = [];
    otherTutorClient.on('comment:reaction_updated', (payload) => otherTutorEvents.push(payload));

    const response = await postReaction(42, 'like');
    const event = await tutorEvent;

    assert.equal(response.status, 200);
    assert.deepEqual(response.body.comment, {
        id: '321',
        author: 'Comment Author',
        text: 'A tutor comment',
        createdAt: CREATED_AT.toISOString(),
        likes: 1,
        dislikes: 0,
        mine: 'like',
    });
    assert.deepEqual(event, {
        commentId: '321',
        tutorId: 7,
        likes: 1,
        dislikes: 0,
    });
    assert.deepEqual(otherTutorEvents, []);
    assert.deepEqual(broadcasts, [{
        room: 'tutor:7',
        payload: event,
        committed: true,
    }]);
});

test('dislike creates a reaction and broadcasts updated counts', async () => {
    const tutorClient = await connectToTutor(7);
    const received = waitForEvent(tutorClient, 'comment:reaction_updated');

    const response = await postReaction(43, 'dislike');

    assert.equal(response.status, 200);
    assert.deepEqual(await received, {
        commentId: '321',
        tutorId: 7,
        likes: 0,
        dislikes: 1,
    });
});

test('counts reactions from different users together', async () => {
    const tutorClient = await connectToTutor(7);
    const received = [];
    tutorClient.on('comment:reaction_updated', (payload) => received.push(payload));

    const likeResponse = await postReaction(42, 'like');
    const dislikeResponse = await postReaction(43, 'dislike');
    await new Promise((resolve) => setTimeout(resolve, 20));

    assert.equal(likeResponse.status, 200);
    assert.equal(dislikeResponse.status, 200);
    assert.deepEqual(dislikeResponse.body.comment, {
        id: '321',
        author: 'Comment Author',
        text: 'A tutor comment',
        createdAt: CREATED_AT.toISOString(),
        likes: 1,
        dislikes: 1,
        mine: 'dislike',
    });
    assert.deepEqual(received, [
        { commentId: '321', tutorId: 7, likes: 1, dislikes: 0 },
        { commentId: '321', tutorId: 7, likes: 1, dislikes: 1 },
    ]);
});

test('changing like to dislike broadcasts the authoritative new counts', async () => {
    reactions.set(reactionKey(321, 42), 'like');
    const tutorClient = await connectToTutor(7);
    const received = waitForEvent(tutorClient, 'comment:reaction_updated');

    const response = await postReaction(42, 'dislike');

    assert.equal(response.status, 200);
    assert.equal(response.body.comment.mine, 'dislike');
    assert.deepEqual(await received, {
        commentId: '321',
        tutorId: 7,
        likes: 0,
        dislikes: 1,
    });
});

test('toggling the same reaction off broadcasts zero counts', async () => {
    reactions.set(reactionKey(321, 42), 'like');
    const tutorClient = await connectToTutor(7);
    const received = waitForEvent(tutorClient, 'comment:reaction_updated');

    const response = await postReaction(42, 'like');

    assert.equal(response.status, 200);
    assert.equal(response.body.comment.mine, null);
    assert.deepEqual(await received, {
        commentId: '321',
        tutorId: 7,
        likes: 0,
        dislikes: 0,
    });
});

test('a failed reaction write does not broadcast', async () => {
    const tutorClient = await connectToTutor(7);
    const events = [];
    tutorClient.on('comment:reaction_updated', (payload) => events.push(payload));
    failWrites = true;

    const response = await postReaction(42, 'like');
    await new Promise((resolve) => setTimeout(resolve, 25));

    assert.equal(response.status, 500);
    assert.deepEqual(response.body, {
        success: false,
        message: 'Failed to update reaction',
    });
    assert.deepEqual(events, []);
    assert.deepEqual(broadcasts, []);
    assert.equal(inTransaction, false);
});

function reactionKey(commentId, userId) {
    return `${commentId}:${userId}`;
}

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
    await new Promise((resolve, reject) => {
        client.timeout(2000).emit('tutor:join', tutorId, (error, response) => {
            if (error) return reject(error);
            if (response?.success !== true) return reject(new Error('Room join failed'));
            resolve();
        });
    });
    return client;
}

async function postReaction(userId, reaction) {
    const response = await fetch(`${url}/api/comments/321/reaction`, {
        method: 'POST',
        headers: {
            'Content-Type': 'application/json',
            'x-test-user': String(userId),
        },
        body: JSON.stringify({ reaction }),
    });
    return { status: response.status, body: await response.json() };
}

function createToken(subject) {
    return jwt.sign({}, JWT_SECRET, {
        subject,
        expiresIn: '1h',
        issuer: JWT_ISSUER,
        audience: JWT_AUDIENCE,
    });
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

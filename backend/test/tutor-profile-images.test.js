const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { createServer } = require('node:http');
const express = require('express');
const jwt = require('jsonwebtoken');
const sharp = require('sharp');
const test = require('node:test');
const { createTutorProfileImageStorage } = require('../tutor-profile-image-storage');
const { createTutorProfileImageHandlers } = require('../tutor-profile-images');

const TEST_SECRET = 'test-secret-with-at-least-thirty-two-characters';

async function setup(t, { existingKey = null, failUpdate = false } = {}) {
    const directory = await fs.mkdtemp(path.join(os.tmpdir(), 'smarttutor-image-test-'));
    const storage = createTutorProfileImageStorage({ directory });
    let currentKey = existingKey;
    const removedKeys = [];
    const pool = {
        async query(sql, values) {
            if (sql.includes('SELECT id, profile_image_key')) {
                assert.deepEqual(values, [42]);
                return { rows: [{ id: 9, profile_image_key: currentKey }] };
            }
            if (sql.includes('UPDATE tutors') && sql.includes('SET profile_image_key = $1')) {
                if (failUpdate) throw new Error('mock database failure');
                currentKey = values[0];
                return { rows: [{ id: 9, profile_image_key: currentKey }] };
            }
            if (sql.includes('SET profile_image_key = NULL')) {
                currentKey = null;
                return { rows: [{ id: 9 }] };
            }
            throw new Error(`Unexpected query: ${sql}`);
        },
    };
    const originalRemove = storage.remove.bind(storage);
    storage.remove = async (key) => {
        removedKeys.push(key);
        return originalRemove(key);
    };

    const handlers = createTutorProfileImageHandlers(pool, storage);
    const app = express();
    const requireTestAuth = (req, res, next) => {
        const authorization = req.headers.authorization;
        if (!authorization?.startsWith('Bearer ')) {
            return res.status(401).json({ success: false });
        }
        try {
            req.auth = jwt.verify(authorization.slice(7), TEST_SECRET, {
                issuer: 'smarttutor-api',
                audience: 'smarttutor-app',
            });
            next();
        } catch {
            return res.status(401).json({ success: false });
        }
    };
    app.post('/api/tutors/me/profile-image', requireTestAuth, handlers.uploadMiddleware, handlers.uploadImage);
    app.delete('/api/tutors/me/profile-image', requireTestAuth, handlers.deleteImage);
    app.get('/api/tutor-profile-images/:key', handlers.getImage);

    const server = createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const baseUrl = `http://127.0.0.1:${server.address().port}`;
    const tokenFor = (role = 'tutor') => jwt.sign(
        { role },
        TEST_SECRET,
        { subject: '42', issuer: 'smarttutor-api', audience: 'smarttutor-app' }
    );

    t.after(async () => {
        await new Promise((resolve) => server.close(resolve));
        await fs.rm(directory, { recursive: true, force: true });
    });
    return {
        baseUrl,
        tokenFor,
        storage,
        removedKeys,
        getCurrentKey: () => currentKey,
        setCurrentKey: (key) => { currentKey = key; },
    };
}

async function pngImage() {
    return sharp({
        create: {
            width: 3,
            height: 2,
            channels: 3,
            background: { r: 20, g: 90, b: 140 },
        },
    }).png().toBuffer();
}

async function upload(baseUrl, token, data = pngImage()) {
    const form = new FormData();
    form.append('image', new Blob([await data], { type: 'image/png' }), 'client-name.png');
    return fetch(`${baseUrl}/api/tutors/me/profile-image`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}` },
        body: form,
    });
}

test('authenticated tutor can upload a validated image and retrieve it', async (t) => {
    const app = await setup(t);
    const response = await upload(app.baseUrl, app.tokenFor());
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.match(body.profile_image_key, /^[a-f0-9-]+\.png$/);
    assert.equal(body.image_url, `/api/tutor-profile-images/${body.profile_image_key}`);
    assert.equal(app.getCurrentKey(), body.profile_image_key);

    const image = await fetch(`${app.baseUrl}${body.image_url}`);
    assert.equal(image.status, 200);
    assert.equal(image.headers.get('content-type'), 'image/png');
    assert.match(image.headers.get('cache-control'), /immutable/);
    assert.equal(image.headers.get('x-content-type-options'), 'nosniff');
});

test('unauthenticated and student uploads are rejected', async (t) => {
    const app = await setup(t);
    const form = new FormData();
    form.append('image', new Blob([await pngImage()], { type: 'image/png' }), 'image.png');
    const unauthenticated = await fetch(`${app.baseUrl}/api/tutors/me/profile-image`, {
        method: 'POST', body: form,
    });
    assert.equal(unauthenticated.status, 401);
    assert.equal((await upload(app.baseUrl, app.tokenFor('student'))).status, 403);
});

test('malformed and oversized images are rejected', async (t) => {
    const app = await setup(t);
    assert.equal((await upload(app.baseUrl, app.tokenFor(), Buffer.from('not an image'))).status, 400);
    assert.equal((await upload(app.baseUrl, app.tokenFor(), Buffer.alloc(5 * 1024 * 1024 + 1))).status, 413);
});

test('replacement stores the new image before removing the previous file', async (t) => {
    const app = await setup(t);
    const oldKey = await app.storage.save(await pngImage());
    app.setCurrentKey(oldKey);
    const response = await upload(app.baseUrl, app.tokenFor());
    assert.equal(response.status, 200);
    const { profile_image_key: newKey } = await response.json();
    assert.notEqual(newKey, oldKey);
    assert.ok(app.removedKeys.includes(oldKey));
    assert.equal(await app.storage.get(oldKey), null);
});

test('successful deletion clears the reference and removes the stored image', async (t) => {
    const app = await setup(t);
    const oldKey = await app.storage.save(await pngImage());
    app.setCurrentKey(oldKey);
    const response = await fetch(`${app.baseUrl}/api/tutors/me/profile-image`, {
        method: 'DELETE', headers: { Authorization: `Bearer ${app.tokenFor()}` },
    });
    assert.equal(response.status, 200);
    assert.equal(app.getCurrentKey(), null);
    assert.equal((await response.json()).profile_image_key, null);
    assert.equal(await app.storage.get(oldKey), null);
});

test('deleting when no image exists succeeds', async (t) => {
    const app = await setup(t);
    const response = await fetch(`${app.baseUrl}/api/tutors/me/profile-image`, {
        method: 'DELETE', headers: { Authorization: `Bearer ${app.tokenFor()}` },
    });
    assert.equal(response.status, 200);
    assert.equal(app.getCurrentKey(), null);
});

test('missing and traversal image keys cannot retrieve files', async (t) => {
    const app = await setup(t);
    const missingKey = `${crypto.randomUUID()}.png`;
    assert.equal((await fetch(`${app.baseUrl}/api/tutor-profile-images/${missingKey}`)).status, 404);
    assert.notEqual((await fetch(`${app.baseUrl}/api/tutor-profile-images/..%2Fsecret`)).status, 200);
});

test('database failure removes the new image and leaves the previous reference intact', async (t) => {
    const app = await setup(t, { failUpdate: true });
    const oldKey = await app.storage.save(await pngImage());
    app.setCurrentKey(oldKey);
    const response = await upload(app.baseUrl, app.tokenFor());
    assert.equal(response.status, 500);
    assert.equal(app.getCurrentKey(), oldKey);
    assert.equal(app.removedKeys.length, 1);
    assert.equal(await app.storage.get(oldKey) !== null, true);
});

test('new tutor discovery and own-profile SQL select the image key', async () => {
    const serverSource = await fs.readFile(path.join(__dirname, '..', 'server.js'), 'utf8');
    const searchSource = await fs.readFile(path.join(__dirname, '..', 'tutor-search.js'), 'utf8');
    const profileSource = await fs.readFile(path.join(__dirname, '..', 'tutor-profiles.js'), 'utf8');
    assert.match(searchSource, /t\.profile_image_key/);
    assert.match(profileSource, /profile_image_key, latitude, longitude/);
    assert.match(serverSource, /\r?\n\s+profile_image_key,\r?\n\s+latitude,/);
    assert.match(searchSource, /t\.profile_image_key,\s+t\.latitude/);
});

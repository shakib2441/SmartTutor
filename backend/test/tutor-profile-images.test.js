const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { createServer } = require('node:http');
const express = require('express');
const jwt = require('jsonwebtoken');
const sharp = require('sharp');
const test = require('node:test');
const { createCloudinaryProfileImageStorage } = require('../cloudinary-profile-image-storage');
const { createTutorProfileImageStorage } = require('../tutor-profile-image-storage');
const { createTutorProfileImageHandlers } = require('../tutor-profile-images');

const TEST_SECRET = 'test-secret-with-at-least-thirty-two-characters';
const IMAGE_FOLDER = 'smarttutor/profile-images';

async function setup(t, {
    failUpdate = false,
    failDeleteDatabase = false,
    failProvider = false,
    missingConfiguration = false,
    tutorOwnerId = 42,
} = {}) {
    const directory = await fs.mkdtemp(path.join(os.tmpdir(), 'smarttutor-image-test-'));
    const objects = new Map();
    const providerCalls = [];
    let providerFails = failProvider;
    const cloudStorage = createCloudinaryProfileImageStorage({
        cloudName: missingConfiguration ? '' : 'smarttutor-test',
        apiKey: missingConfiguration ? '' : 'test-api-key',
        apiSecret: missingConfiguration ? '' : 'test-api-secret',
        fetchImpl: async (url, options) => {
            providerCalls.push({ url, options });
            if (providerFails) throw new Error('test network failure');
            if (url.endsWith('/image/upload')) {
                const publicId = options.body.get('public_id');
                const key = `${options.body.get('folder')}/${publicId}`;
                objects.set(key, Buffer.from(await options.body.get('file').arrayBuffer()));
                return new Response(JSON.stringify({
                    public_id: key,
                    secure_url: `https://res.cloudinary.com/smarttutor-test/image/upload/${key}.png`,
                }), { status: 200 });
            }
            const body = new URLSearchParams(options.body);
            objects.delete(body.get('public_id'));
            return new Response(JSON.stringify({ result: 'ok' }), { status: 200 });
        },
        now: () => 1234567890,
    });
    const legacyStorage = createTutorProfileImageStorage({ directory });
    const profiles = {
        tutor: {
            id: 9,
            user_id: tutorOwnerId,
            profile_image_key: null,
            profile_image_url: null,
        },
        student: { id: 42, profile_image_key: null, profile_image_url: null },
    };
    const pool = {
        async query(sql, values) {
            const role = sql.includes('tutors') ? 'tutor' : 'student';
            const profile = profiles[role];
            if (sql.includes('SELECT id, profile_image_key')) {
                if (role === 'tutor' && profile.user_id !== values[0]) {
                    return { rows: [] };
                }
                return { rows: [{ ...profile }] };
            }
            if (sql.includes('SET profile_image_key = $1')) {
                if (failUpdate) throw new Error('mock database failure');
                profile.profile_image_key = values[0];
                profile.profile_image_url = values[1];
                return { rows: [{ ...profile }] };
            }
            if (sql.includes('SET profile_image_key = NULL')) {
                if (failDeleteDatabase) throw new Error('mock database failure');
                profile.profile_image_key = null;
                profile.profile_image_url = null;
                return { rows: [{ id: profile.id }] };
            }
            throw new Error(`Unexpected query: ${sql}`);
        },
    };
    const handlers = createTutorProfileImageHandlers(pool, cloudStorage, legacyStorage);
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
    for (const role of ['tutor', 'student']) {
        const route = `/api/${role}s/me/profile-image`;
        app.post(
            route,
            requireTestAuth,
            handlers.uploadMiddlewareForRole(role),
            handlers.uploadImageForRole(role)
        );
        app.delete(route, requireTestAuth, handlers.deleteImageForRole(role));
    }
    app.get('/api/tutor-profile-images/:key', handlers.getLegacyImage);

    const server = createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const baseUrl = `http://127.0.0.1:${server.address().port}`;
    const tokenFor = (role = 'tutor', userId = 42) => jwt.sign(
        { role },
        TEST_SECRET,
        { subject: String(userId), issuer: 'smarttutor-api', audience: 'smarttutor-app' }
    );

    t.after(async () => {
        await new Promise((resolve) => server.close(resolve));
        await fs.rm(directory, { recursive: true, force: true });
    });
    return {
        baseUrl,
        tokenFor,
        cloudStorage,
        legacyStorage,
        objects,
        providerCalls,
        profiles,
        setProviderFails: (value) => { providerFails = value; },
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

async function upload(baseUrl, token, data = pngImage(), {
    route = 'tutors',
    contentType = 'image/png',
    filename = 'client-name.png',
} = {}) {
    const form = new FormData();
    form.append('image', new Blob([await data], { type: contentType }), filename);
    return fetch(`${baseUrl}/api/${route}/me/profile-image`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}` },
        body: form,
    });
}

test('authenticated tutor uploads to Cloudinary and persists its URL and public ID', async (t) => {
    const app = await setup(t);
    const response = await upload(app.baseUrl, app.tokenFor());
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.match(body.profile_image_key, /^smarttutor\/profile-images\/[a-f0-9-]+$/);
    assert.equal(
        body.profile_image_url,
        `https://res.cloudinary.com/smarttutor-test/image/upload/${body.profile_image_key}.png`
    );
    assert.equal(body.image_url, body.profile_image_url);
    assert.equal(app.profiles.tutor.profile_image_key, body.profile_image_key);
    assert.equal(app.profiles.tutor.profile_image_url, body.profile_image_url);
    assert.equal(app.objects.has(body.profile_image_key), true);
    assert.equal(app.providerCalls[0].url, 'https://api.cloudinary.com/v1_1/smarttutor-test/image/upload');
});

test('unlinked legacy tutor profiles and profiles owned by another user cannot be claimed', async (t) => {
    const unlinked = await setup(t, { tutorOwnerId: null });
    const unlinkedResponse = await upload(
        unlinked.baseUrl,
        unlinked.tokenFor('tutor', 42)
    );
    assert.equal(unlinkedResponse.status, 404);
    assert.equal(unlinked.providerCalls.length, 0);
    assert.equal(unlinked.profiles.tutor.profile_image_key, null);

    const linked = await setup(t);
    const otherOwnerResponse = await upload(
        linked.baseUrl,
        linked.tokenFor('tutor', 43)
    );
    assert.equal(otherOwnerResponse.status, 404);
    assert.equal(linked.providerCalls.length, 0);
    assert.equal(linked.profiles.tutor.profile_image_key, null);

    const ownerResponse = await upload(
        linked.baseUrl,
        linked.tokenFor('tutor', 42)
    );
    assert.equal(ownerResponse.status, 200);
});

test('student images use the authenticated student record and remain role protected', async (t) => {
    const app = await setup(t);
    const response = await upload(app.baseUrl, app.tokenFor('student'), await pngImage(), {
        route: 'students',
    });
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(app.profiles.student.profile_image_key, body.profile_image_key);
    assert.equal(app.profiles.student.profile_image_url, body.profile_image_url);
    assert.equal((await upload(app.baseUrl, app.tokenFor('tutor'), await pngImage(), {
        route: 'students',
    })).status, 403);
    assert.equal((await fetch(`${app.baseUrl}/api/tutors/me/profile-image`, {
        method: 'DELETE',
        headers: { Authorization: `Bearer ${app.tokenFor('student')}` },
    })).status, 403);
});

test('unauthenticated uploads and unsupported MIME types are rejected', async (t) => {
    const app = await setup(t);
    const form = new FormData();
    form.append('image', new Blob([await pngImage()], { type: 'image/png' }), 'image.png');
    const unauthenticated = await fetch(`${app.baseUrl}/api/tutors/me/profile-image`, {
        method: 'POST', body: form,
    });
    assert.equal(unauthenticated.status, 401);
    assert.equal((await upload(app.baseUrl, app.tokenFor(), Buffer.from('not an image'))).status, 400);
    assert.equal((await upload(app.baseUrl, app.tokenFor(), await pngImage(), {
        contentType: 'text/plain',
        filename: 'image.txt',
    })).status, 400);
    assert.equal((await upload(app.baseUrl, app.tokenFor(), await pngImage(), {
        filename: 'image.txt',
    })).status, 400);
    assert.equal((await upload(
        app.baseUrl,
        app.tokenFor(),
        Buffer.alloc(5 * 1024 * 1024 + 1)
    )).status, 413);
});

test('missing Cloudinary configuration returns a safe unavailable response', async (t) => {
    const app = await setup(t, { missingConfiguration: true });
    const response = await upload(app.baseUrl, app.tokenFor());

    assert.equal(response.status, 503);
    assert.equal((await response.json()).success, false);
    assert.equal(app.providerCalls.length, 0);
    assert.equal(app.profiles.tutor.profile_image_key, null);
});

test('replacement uploads the new image before removing the old Cloudinary object', async (t) => {
    const app = await setup(t);
    const oldImage = await app.cloudStorage.upload(await pngImage());
    app.profiles.tutor.profile_image_key = oldImage.publicId;
    app.profiles.tutor.profile_image_url = oldImage.url;
    const response = await upload(app.baseUrl, app.tokenFor());
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.notEqual(body.profile_image_key, oldImage.publicId);
    assert.equal(app.objects.has(oldImage.publicId), false);
    assert.equal(app.objects.has(body.profile_image_key), true);
    assert.equal(app.profiles.tutor.profile_image_url, body.profile_image_url);
});

test('deletion removes the Cloudinary object and clears stored image fields', async (t) => {
    const app = await setup(t);
    const image = await app.cloudStorage.upload(await pngImage());
    app.profiles.tutor.profile_image_key = image.publicId;
    app.profiles.tutor.profile_image_url = image.url;
    const response = await fetch(`${app.baseUrl}/api/tutors/me/profile-image`, {
        method: 'DELETE', headers: { Authorization: `Bearer ${app.tokenFor()}` },
    });
    assert.equal(response.status, 200);
    assert.equal(app.profiles.tutor.profile_image_key, null);
    assert.equal(app.profiles.tutor.profile_image_url, null);
    assert.equal(app.objects.has(image.publicId), false);
});

test('cloud provider failure is explicit and leaves the current image unchanged', async (t) => {
    const app = await setup(t, { failProvider: true });
    app.profiles.tutor.profile_image_key = 'smarttutor/profile-images/existing';
    app.profiles.tutor.profile_image_url = 'https://res.cloudinary.com/example/image/upload/existing';
    const response = await upload(app.baseUrl, app.tokenFor());
    assert.equal(response.status, 502);
    assert.equal(app.profiles.tutor.profile_image_key, 'smarttutor/profile-images/existing');
    assert.equal((await response.json()).success, false);
});

test('database failure cleans up the newly uploaded cloud image', async (t) => {
    const app = await setup(t, { failUpdate: true });
    const response = await upload(app.baseUrl, app.tokenFor());
    assert.equal(response.status, 500);
    assert.equal(app.objects.size, 0);
    assert.equal(app.profiles.tutor.profile_image_key, null);
});

test('database deletion failure preserves the profile image and cloud object', async (t) => {
    const app = await setup(t, { failDeleteDatabase: true });
    const image = await app.cloudStorage.upload(await pngImage());
    app.profiles.tutor.profile_image_key = image.publicId;
    app.profiles.tutor.profile_image_url = image.url;

    const response = await fetch(`${app.baseUrl}/api/tutors/me/profile-image`, {
        method: 'DELETE',
        headers: { Authorization: `Bearer ${app.tokenFor()}` },
    });

    assert.equal(response.status, 500);
    assert.equal(app.profiles.tutor.profile_image_key, image.publicId);
    assert.equal(app.objects.has(image.publicId), true);
});

test('cloud cleanup failure after deletion returns a warning without a broken profile reference', async (t) => {
    const app = await setup(t);
    const image = await app.cloudStorage.upload(await pngImage());
    app.profiles.tutor.profile_image_key = image.publicId;
    app.profiles.tutor.profile_image_url = image.url;
    app.setProviderFails(true);

    const response = await fetch(`${app.baseUrl}/api/tutors/me/profile-image`, {
        method: 'DELETE',
        headers: { Authorization: `Bearer ${app.tokenFor()}` },
    });

    assert.equal(response.status, 200);
    assert.equal((await response.json()).cleanup_warning, true);
    assert.equal(app.profiles.tutor.profile_image_key, null);
    assert.equal(app.objects.has(image.publicId), true);
});

test('legacy local profile images remain retrievable while cloud URLs persist for new images', async (t) => {
    const app = await setup(t);
    const oldKey = await app.legacyStorage.save(await pngImage());
    const legacy = await fetch(`${app.baseUrl}/api/tutor-profile-images/${oldKey}`);
    assert.equal(legacy.status, 200);
    assert.equal(legacy.headers.get('content-type'), 'image/png');
    assert.match(legacy.headers.get('cache-control'), /immutable/);
});

test('tutor profile and discovery queries include the persisted cloud URL', async () => {
    const serverSource = await fs.readFile(path.join(__dirname, '..', 'server.js'), 'utf8');
    const searchSource = await fs.readFile(path.join(__dirname, '..', 'tutor-search.js'), 'utf8');
    const profileSource = await fs.readFile(path.join(__dirname, '..', 'tutor-profiles.js'), 'utf8');
    const bookingSource = await fs.readFile(path.join(__dirname, '..', 'bookings.js'), 'utf8');
    assert.match(searchSource, /t\.profile_image_key,\s+t\.profile_image_url/);
    assert.match(profileSource, /t\.profile_image_key,\s+t\.profile_image_url,\s+t\.latitude, t\.longitude/);
    assert.match(serverSource, /t\.profile_image_key,\s+t\.profile_image_url,\s+t\.latitude,/);
    assert.match(serverSource, /profile_image_key, profile_image_url, created_at/);
    assert.match(bookingSource, /t\.profile_image_key, t\.profile_image_url/);
});

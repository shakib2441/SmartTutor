const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const sharp = require('sharp');
const test = require('node:test');
const {
    createCloudinaryProfileImageStorage,
    MAX_IMAGE_BYTES,
} = require('../cloudinary-profile-image-storage');

async function image() {
    return sharp({
        create: {
            width: 2,
            height: 2,
            channels: 3,
            background: { r: 30, g: 90, b: 140 },
        },
    }).png().toBuffer();
}

function expectedSignature(params, secret) {
    const payload = Object.keys(params)
        .sort()
        .map((key) => `${key}=${params[key]}`)
        .join('&');
    return crypto.createHash('sha1').update(`${payload}${secret}`).digest('hex');
}

test('signs Cloudinary uploads and returns the verified secure URL and public ID', async () => {
    let request;
    const storage = createCloudinaryProfileImageStorage({
        cloudName: 'cloud-test',
        apiKey: 'key-test',
        apiSecret: 'secret-test',
        now: () => 12345,
        fetchImpl: async (url, options) => {
            request = { url, options };
            const publicId = options.body.get('public_id');
            return new Response(JSON.stringify({
                public_id: `smarttutor/profile-images/${publicId}`,
                secure_url: `https://res.cloudinary.com/cloud-test/image/upload/smarttutor/profile-images/${publicId}.png`,
            }), { status: 200 });
        },
    });

    const uploaded = await storage.upload(await image());
    const form = request.options.body;
    assert.equal(
        form.get('signature'),
        expectedSignature({
            folder: 'smarttutor/profile-images',
            public_id: form.get('public_id'),
            timestamp: '12345',
        }, 'secret-test')
    );
    assert.equal(form.get('api_key'), 'key-test');
    assert.equal(form.has('api_secret'), false);
    assert.equal(uploaded.publicId, `smarttutor/profile-images/${form.get('public_id')}`);
    assert.match(uploaded.url, /^https:\/\/res\.cloudinary\.com\/cloud-test\//);
    assert.equal(request.url, 'https://api.cloudinary.com/v1_1/cloud-test/image/upload');
});

test('signs Cloudinary deletion and accepts idempotent not-found responses', async () => {
    let request;
    const storage = createCloudinaryProfileImageStorage({
        cloudName: 'cloud-test',
        apiKey: 'key-test',
        apiSecret: 'secret-test',
        now: () => 12345,
        fetchImpl: async (url, options) => {
            request = { url, options };
            return new Response(JSON.stringify({ result: 'not found' }), { status: 200 });
        },
    });

    const removed = await storage.remove('smarttutor/profile-images/abc');
    const body = new URLSearchParams(request.options.body);
    assert.equal(removed, false);
    assert.equal(
        body.get('signature'),
        expectedSignature({
            public_id: 'smarttutor/profile-images/abc',
            timestamp: '12345',
        }, 'secret-test')
    );
    assert.equal(request.url, 'https://api.cloudinary.com/v1_1/cloud-test/image/destroy');
});

test('rejects invalid images and reports missing credentials without attempting a request', async () => {
    let called = false;
    const storage = createCloudinaryProfileImageStorage({
        cloudName: 'cloud-test',
        apiKey: '',
        apiSecret: 'secret-test',
        fetchImpl: async () => {
            called = true;
            throw new Error('unexpected network call');
        },
    });

    await assert.rejects(storage.upload(await image()), { code: 'CLOUD_STORAGE_NOT_CONFIGURED' });
    assert.equal(storage.isConfigured(), false);
    assert.equal(called, false);

    const configured = createCloudinaryProfileImageStorage({
        cloudName: 'cloud-test',
        apiKey: 'key-test',
        apiSecret: 'secret-test',
        fetchImpl: async () => {
            called = true;
            throw new Error('unexpected network call');
        },
    });
    await assert.rejects(configured.upload(Buffer.from('not an image')), { code: 'INVALID_IMAGE' });
    await assert.rejects(configured.upload(Buffer.alloc(MAX_IMAGE_BYTES + 1)), {
        code: 'IMAGE_TOO_LARGE',
    });
    assert.equal(called, false);
    assert.equal(called, false);
});

test('removes an uploaded object if Cloudinary returns an invalid secure URL', async () => {
    const calls = [];
    const storage = createCloudinaryProfileImageStorage({
        cloudName: 'cloud-test',
        apiKey: 'key-test',
        apiSecret: 'secret-test',
        fetchImpl: async (url, options) => {
            calls.push(url);
            if (url.endsWith('/image/upload')) {
                const publicId = options.body.get('public_id');
                return new Response(JSON.stringify({
                    public_id: `smarttutor/profile-images/${publicId}`,
                    secure_url: 'https://invalid.example/image.png',
                }), { status: 200 });
            }
            return new Response(JSON.stringify({ result: 'ok' }), { status: 200 });
        },
    });

    await assert.rejects(storage.upload(await image()), { code: 'CLOUD_STORAGE_FAILED' });
    assert.deepEqual(calls, [
        'https://api.cloudinary.com/v1_1/cloud-test/image/upload',
        'https://api.cloudinary.com/v1_1/cloud-test/image/destroy',
    ]);
});

test('converts Cloudinary network and provider errors into safe failures', async () => {
    for (const fetchImpl of [
        async () => { throw new Error('private provider response'); },
        async () => new Response('private provider response', { status: 500 }),
    ]) {
        const storage = createCloudinaryProfileImageStorage({
            cloudName: 'cloud-test',
            apiKey: 'key-test',
            apiSecret: 'secret-test',
            fetchImpl,
        });
        await assert.rejects(storage.upload(await image()), {
            code: 'CLOUD_STORAGE_FAILED',
        });
    }
});

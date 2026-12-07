const crypto = require('crypto');
const sharp = require('sharp');

const IMAGE_FORMATS = new Map([
    ['jpeg', { extension: 'jpg', contentType: 'image/jpeg' }],
    ['png', { extension: 'png', contentType: 'image/png' }],
    ['webp', { extension: 'webp', contentType: 'image/webp' }],
]);

const MAX_IMAGE_BYTES = 5 * 1024 * 1024;

function createCloudinaryProfileImageStorage({
    cloudName = process.env.CLOUDINARY_CLOUD_NAME,
    apiKey = process.env.CLOUDINARY_API_KEY,
    apiSecret = process.env.CLOUDINARY_API_SECRET,
    folder = process.env.CLOUDINARY_PROFILE_IMAGE_FOLDER || 'smarttutor/profile-images',
    fetchImpl = globalThis.fetch,
    now = () => Math.floor(Date.now() / 1000),
} = {}) {
    cloudName = typeof cloudName === 'string' ? cloudName.trim() : '';
    apiKey = typeof apiKey === 'string' ? apiKey.trim() : '';
    apiSecret = typeof apiSecret === 'string' ? apiSecret.trim() : '';
    const configured = Boolean(cloudName && apiKey && apiSecret);
    const normalizedFolder = folder.replace(/^\/+|\/+$/g, '');

    function signature(params) {
        const payload = Object.keys(params)
            .sort()
            .map((key) => `${key}=${params[key]}`)
            .join('&');
        return crypto
            .createHash('sha1')
            .update(`${payload}${apiSecret}`)
            .digest('hex');
    }

    function requireConfiguration() {
        if (!configured) {
            throw Object.assign(new Error('Cloud image storage is not configured.'), {
                code: 'CLOUD_STORAGE_NOT_CONFIGURED',
            });
        }
    }

    async function prepareImage(buffer) {
        if (!Buffer.isBuffer(buffer) || buffer.length === 0 || buffer.length > MAX_IMAGE_BYTES) {
            throw Object.assign(new Error('Unsupported or invalid image.'), {
                code: buffer?.length > MAX_IMAGE_BYTES ? 'IMAGE_TOO_LARGE' : 'INVALID_IMAGE',
            });
        }

        let metadata;
        try {
            metadata = await sharp(buffer, {
                failOn: 'error',
                limitInputPixels: 20_000_000,
            }).metadata();
        } catch {
            throw Object.assign(new Error('Unsupported or invalid image.'), {
                code: 'INVALID_IMAGE',
            });
        }

        const format = IMAGE_FORMATS.get(metadata.format);
        if (
            !format ||
            !metadata.width ||
            !metadata.height ||
            metadata.width > 6000 ||
            metadata.height > 6000
        ) {
            throw Object.assign(new Error('Unsupported or invalid image.'), {
                code: 'INVALID_IMAGE',
            });
        }

        let output = sharp(buffer, {
            failOn: 'error',
            limitInputPixels: 20_000_000,
        }).rotate();
        if (metadata.format === 'jpeg') {
            output = output.jpeg({ quality: 86, mozjpeg: true });
        } else if (metadata.format === 'png') {
            output = output.png({ compressionLevel: 8 });
        } else {
            output = output.webp({ quality: 86 });
        }

        const normalized = await output.resize({
            width: 1200,
            height: 1200,
            fit: 'inside',
            withoutEnlargement: true,
        }).toBuffer();

        return { buffer: normalized, format };
    }

    async function readProviderResponse(response) {
        if (!response.ok) {
            throw Object.assign(new Error('Cloud image provider request failed.'), {
                code: 'CLOUD_STORAGE_FAILED',
            });
        }
        try {
            return await response.json();
        } catch {
            throw Object.assign(new Error('Cloud image provider response was invalid.'), {
                code: 'CLOUD_STORAGE_FAILED',
            });
        }
    }

    async function remove(publicId) {
        requireConfiguration();
        if (typeof publicId !== 'string' || !publicId.startsWith(`${normalizedFolder}/`)) {
            throw Object.assign(new Error('Invalid cloud image reference.'), {
                code: 'INVALID_IMAGE_REFERENCE',
            });
        }

        const timestamp = now();
        const params = { public_id: publicId, timestamp: String(timestamp) };
        const body = new URLSearchParams({
            api_key: apiKey,
            public_id: publicId,
            timestamp: String(timestamp),
            signature: signature(params),
        });
        let response;
        try {
            response = await fetchImpl(
                `https://api.cloudinary.com/v1_1/${encodeURIComponent(cloudName)}/image/destroy`,
                {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
                    body,
                    signal: AbortSignal.timeout(15000),
                }
            );
        } catch {
            throw Object.assign(new Error('Cloud image provider is unavailable.'), {
                code: 'CLOUD_STORAGE_FAILED',
            });
        }

        const data = await readProviderResponse(response);
        if (!['ok', 'not found'].includes(data.result)) {
            throw Object.assign(new Error('Cloud image provider could not remove the image.'), {
                code: 'CLOUD_STORAGE_FAILED',
            });
        }
        return data.result === 'ok';
    }

    return {
        isConfigured: () => configured,

        async upload(buffer) {
            requireConfiguration();
            const { buffer: normalized, format } = await prepareImage(buffer);
            const timestamp = now();
            const publicId = crypto.randomUUID();
            const params = {
                folder: normalizedFolder,
                public_id: publicId,
                timestamp: String(timestamp),
            };
            const form = new FormData();
            form.append('file', new Blob([normalized], { type: format.contentType }), `profile.${format.extension}`);
            form.append('api_key', apiKey);
            form.append('folder', normalizedFolder);
            form.append('public_id', publicId);
            form.append('timestamp', String(timestamp));
            form.append('signature', signature(params));

            let response;
            try {
                response = await fetchImpl(
                    `https://api.cloudinary.com/v1_1/${encodeURIComponent(cloudName)}/image/upload`,
                    { method: 'POST', body: form, signal: AbortSignal.timeout(15000) }
                );
            } catch {
                throw Object.assign(new Error('Cloud image provider is unavailable.'), {
                    code: 'CLOUD_STORAGE_FAILED',
                });
            }

            const data = await readProviderResponse(response);
            const expectedPublicId = `${normalizedFolder}/${publicId}`;
            let secureUrl;
            try {
                secureUrl = new URL(data?.secure_url);
            } catch {
                secureUrl = null;
            }
            if (
                !data ||
                typeof data !== 'object' ||
                Array.isArray(data) ||
                data.public_id !== expectedPublicId ||
                !secureUrl ||
                secureUrl.origin !== 'https://res.cloudinary.com' ||
                !secureUrl.pathname.startsWith(`/${cloudName}/image/upload/`)
            ) {
                try {
                    await remove(expectedPublicId);
                } catch {
                    console.error('Could not clean up an invalid Cloudinary upload response.');
                }
                throw Object.assign(new Error('Cloud image provider response was invalid.'), {
                    code: 'CLOUD_STORAGE_FAILED',
                });
            }

            return { publicId: data.public_id, url: secureUrl.toString() };
        },

        remove,
    };
}

module.exports = { createCloudinaryProfileImageStorage, MAX_IMAGE_BYTES };

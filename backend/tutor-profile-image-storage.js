const crypto = require('crypto');
const fs = require('fs/promises');
const os = require('os');
const path = require('path');
const sharp = require('sharp');

const IMAGE_FORMATS = new Map([
    ['jpeg', { extension: 'jpg', contentType: 'image/jpeg' }],
    ['png', { extension: 'png', contentType: 'image/png' }],
    ['webp', { extension: 'webp', contentType: 'image/webp' }],
]);

const KEY_PATTERN = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}\.(jpg|png|webp)$/;

function createTutorProfileImageStorage({
    directory = process.env.TUTOR_PROFILE_IMAGE_DIR ||
        path.join(os.homedir(), '.smarttutor', 'tutor-profile-images'),
} = {}) {
    const root = path.resolve(directory);

    async function ensureDirectory() {
        await fs.mkdir(root, { recursive: true, mode: 0o700 });
    }

    function imagePath(key) {
        if (typeof key !== 'string' || !KEY_PATTERN.test(key)) {
            return null;
        }

        const resolved = path.resolve(root, key);
        return path.dirname(resolved) === root ? resolved : null;
    }

    return {
        async save(buffer) {
            await ensureDirectory();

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

            const key = `${crypto.randomUUID()}.${format.extension}`;
            const destination = imagePath(key);
            const temporary = path.join(root, `.tmp-${crypto.randomUUID()}`);

            try {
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

                output = output.resize({
                    width: 1200,
                    height: 1200,
                    fit: 'inside',
                    withoutEnlargement: true,
                });
                const normalized = await output.toBuffer().catch(() => {
                    throw Object.assign(new Error('Unsupported or invalid image.'), {
                        code: 'INVALID_IMAGE',
                    });
                });
                await fs.writeFile(temporary, normalized, {
                    flag: 'wx',
                    mode: 0o600,
                });
                await fs.rename(temporary, destination);
                return key;
            } catch (error) {
                await fs.rm(temporary, { force: true }).catch(() => {});
                throw error;
            }
        },

        async remove(key) {
            const target = imagePath(key);
            if (!target) return false;

            try {
                await fs.unlink(target);
                return true;
            } catch (error) {
                if (error.code === 'ENOENT') return false;
                throw error;
            }
        },

        async get(key) {
            const target = imagePath(key);
            if (!target) return null;

            try {
                const info = await fs.lstat(target);
                if (!info.isFile()) return null;
                return {
                    path: target,
                    contentType: IMAGE_FORMATS.get(path.extname(target).slice(1) === 'jpg'
                        ? 'jpeg'
                        : path.extname(target).slice(1))?.contentType,
                };
            } catch (error) {
                if (error.code === 'ENOENT') return null;
                throw error;
            }
        },

        isValidKey(key) {
            return imagePath(key) !== null;
        },

        async ensureDirectory() {
            await ensureDirectory();
        },
    };
}

module.exports = { createTutorProfileImageStorage };

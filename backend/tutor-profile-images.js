const multer = require('multer');
const path = require('path');

const MAX_IMAGE_BYTES = 5 * 1024 * 1024;
const ACCEPTED_MIME_TYPES = new Set([
    'image/jpeg',
    'image/png',
    'image/webp',
    'application/octet-stream',
]);
const ACCEPTED_EXTENSIONS = new Set(['.jpg', '.jpeg', '.png', '.webp']);

const ROLE_PROFILES = {
    tutor: {
        table: 'tutors',
        ownerColumn: 'user_id',
        missingMessage: 'Please create your tutor profile first.',
    },
    student: {
        table: 'users',
        ownerColumn: 'id',
        missingMessage: 'Student account was not found.',
    },
};

function createTutorProfileImageHandlers(pool, cloudStorage, legacyStorage = null) {
    const upload = multer({
        storage: multer.memoryStorage(),
        limits: { fileSize: MAX_IMAGE_BYTES, files: 1, fields: 0 },
    }).single('image');

    function uploadMiddlewareForRole(role) {
        return function profileImageUploadMiddleware(req, res, next) {
            if (req.auth?.role !== role) {
                return res.status(403).json({
                    success: false,
                    message: `Only ${role} accounts can upload profile images.`,
                });
            }

            upload(req, res, (error) => {
                if (!error) {
                    const extension = req.file
                        ? path.extname(req.file.originalname).toLowerCase()
                        : '';
                    if (
                        req.file &&
                        (!ACCEPTED_MIME_TYPES.has(req.file.mimetype) ||
                            !ACCEPTED_EXTENSIONS.has(extension))
                    ) {
                        return res.status(400).json({
                            success: false,
                            message: 'Choose a JPEG, PNG, or WebP image.',
                        });
                    }
                    return next();
                }

                if (error instanceof multer.MulterError) {
                    if (error.code === 'LIMIT_FILE_SIZE') {
                        return res.status(413).json({
                            success: false,
                            message: 'Image must be 5 MB or smaller.',
                        });
                    }

                    return res.status(400).json({
                        success: false,
                        message: 'Upload exactly one image using the "image" field.',
                    });
                }

                return res.status(400).json({
                    success: false,
                    message: 'Could not read the uploaded image.',
                });
            });
        };
    }

    async function removeOldImage(publicId) {
        if (!publicId) return;
        if (legacyStorage?.isValidKey(publicId)) {
            await legacyStorage.remove(publicId);
        } else {
            await cloudStorage.remove(publicId);
        }
    }

    function uploadImageForRole(role) {
        const profile = ROLE_PROFILES[role];
        if (!profile) throw new Error('Unsupported profile image role.');

        return async function uploadImage(req, res) {
            if (req.auth?.role !== role) {
                return res.status(403).json({
                    success: false,
                    message: `Only ${role} accounts can upload profile images.`,
                });
            }

            if (!req.file || !req.file.buffer) {
                return res.status(400).json({
                    success: false,
                    message: 'An image file is required.',
                });
            }

            const userId = Number(req.auth.sub);
            let uploaded;
            try {
                const existing = await pool.query(
                    `SELECT id, profile_image_key
                     FROM ${profile.table}
                     WHERE ${profile.ownerColumn} = $1
                     ${role === 'student' ? "AND role = 'student'" : ''}
                     LIMIT 1`,
                    [userId]
                );

                if (existing.rows.length === 0) {
                    return res.status(404).json({
                        success: false,
                        message: profile.missingMessage,
                    });
                }

                uploaded = await cloudStorage.upload(req.file.buffer);
                const updated = await pool.query(
                    `UPDATE ${profile.table}
                     SET profile_image_key = $1, profile_image_url = $2
                     WHERE id = $3 AND ${profile.ownerColumn} = $4
                     ${role === 'student' ? "AND role = 'student'" : ''}
                     RETURNING id, profile_image_key, profile_image_url`,
                    [uploaded.publicId, uploaded.url, existing.rows[0].id, userId]
                );

                if (updated.rows.length === 0) {
                    await cloudStorage.remove(uploaded.publicId);
                    return res.status(404).json({
                        success: false,
                        message: 'Profile was not found.',
                    });
                }

                const oldKey = existing.rows[0].profile_image_key;
                let cleanupWarning = false;
                if (oldKey && oldKey !== uploaded.publicId) {
                    try {
                        await removeOldImage(oldKey);
                    } catch (error) {
                        cleanupWarning = true;
                        console.error('Could not remove replaced profile image:', error.message);
                    }
                }

                return res.status(200).json({
                    success: true,
                    profile_image_key: uploaded.publicId,
                    profile_image_url: uploaded.url,
                    image_url: uploaded.url,
                    cleanup_warning: cleanupWarning,
                });
            } catch (error) {
                if (uploaded?.publicId) {
                    await cloudStorage.remove(uploaded.publicId).catch((cleanupError) => {
                        console.error('Could not clean up failed profile image:', cleanupError.message);
                    });
                }

                if (error.code === 'INVALID_IMAGE' || error.code === 'IMAGE_TOO_LARGE') {
                    return res.status(error.code === 'IMAGE_TOO_LARGE' ? 413 : 400).json({
                        success: false,
                        message: error.code === 'IMAGE_TOO_LARGE'
                            ? 'Image must be 5 MB or smaller.'
                            : 'The uploaded file is not a valid JPEG, PNG, or WebP image.',
                    });
                }
                if (error.code === 'CLOUD_STORAGE_NOT_CONFIGURED') {
                    return res.status(503).json({
                        success: false,
                        message: 'Profile image storage is not configured. Please contact support.',
                    });
                }
                if (error.code === 'CLOUD_STORAGE_FAILED') {
                    return res.status(502).json({
                        success: false,
                        message: 'Cloud image storage is unavailable. Please try again.',
                    });
                }

                console.error('Profile image upload failed:', error.message);
                return res.status(500).json({
                    success: false,
                    message: 'Could not save the profile image.',
                });
            }
        };
    }

    function deleteImageForRole(role) {
        const profile = ROLE_PROFILES[role];
        if (!profile) throw new Error('Unsupported profile image role.');

        return async function deleteImage(req, res) {
            if (req.auth?.role !== role) {
                return res.status(403).json({
                    success: false,
                    message: `Only ${role} accounts can remove profile images.`,
                });
            }

            const userId = Number(req.auth.sub);
            try {
                const existing = await pool.query(
                    `SELECT id, profile_image_key
                     FROM ${profile.table}
                     WHERE ${profile.ownerColumn} = $1
                     ${role === 'student' ? "AND role = 'student'" : ''}
                     LIMIT 1`,
                    [userId]
                );

                if (existing.rows.length === 0) {
                    return res.status(404).json({
                        success: false,
                        message: profile.missingMessage,
                    });
                }

                const oldKey = existing.rows[0].profile_image_key;
                const result = await pool.query(
                    `UPDATE ${profile.table}
                     SET profile_image_key = NULL, profile_image_url = NULL
                     WHERE id = $1 AND ${profile.ownerColumn} = $2
                     ${role === 'student' ? "AND role = 'student'" : ''}
                     RETURNING id`,
                    [existing.rows[0].id, userId]
                );

                if (result.rows.length === 0) {
                    return res.status(404).json({
                        success: false,
                        message: 'Profile was not found.',
                    });
                }

                let cleanupWarning = false;
                if (oldKey) {
                    try {
                        await removeOldImage(oldKey);
                    } catch (error) {
                        cleanupWarning = true;
                        console.error('Could not remove deleted profile image:', error.message);
                    }
                }

                return res.status(200).json({
                    success: true,
                    profile_image_key: null,
                    profile_image_url: null,
                    image_url: null,
                    cleanup_warning: cleanupWarning,
                });
            } catch (error) {
                if (error.code === 'CLOUD_STORAGE_NOT_CONFIGURED') {
                    return res.status(503).json({
                        success: false,
                        message: 'Profile image storage is not configured. Please contact support.',
                    });
                }
                if (error.code === 'CLOUD_STORAGE_FAILED') {
                    return res.status(502).json({
                        success: false,
                        message: 'Could not remove the cloud image. Please try again.',
                    });
                }
                console.error('Profile image deletion failed:', error.message);
                return res.status(500).json({
                    success: false,
                    message: 'Could not remove the profile image.',
                });
            }
        };
    }

    async function getLegacyImage(req, res) {
        if (!legacyStorage) {
            return res.status(404).json({
                success: false,
                message: 'Profile image not found.',
            });
        }

        const key = req.params.key;
        if (!legacyStorage.isValidKey(key)) {
            return res.status(400).json({
                success: false,
                message: 'Invalid image key.',
            });
        }

        try {
            const image = await legacyStorage.get(key);
            if (!image) {
                return res.status(404).json({
                    success: false,
                    message: 'Profile image not found.',
                });
            }

            res.set({
                'Content-Type': image.contentType,
                'Cache-Control': 'public, max-age=86400, immutable',
                'X-Content-Type-Options': 'nosniff',
            });
            return res.sendFile(image.path, (error) => {
                if (error && !res.headersSent) {
                    res.status(error.statusCode === 404 ? 404 : 500).json({
                        success: false,
                        message: error.statusCode === 404
                            ? 'Profile image not found.'
                            : 'Could not retrieve the profile image.',
                    });
                }
            });
        } catch (error) {
            console.error('Legacy profile image retrieval failed:', error.message);
            return res.status(500).json({
                success: false,
                message: 'Could not retrieve the profile image.',
            });
        }
    }

    return {
        uploadMiddlewareForRole,
        uploadImageForRole,
        deleteImageForRole,
        getLegacyImage,
    };
}

module.exports = {
    createTutorProfileImageHandlers,
    MAX_IMAGE_BYTES,
};

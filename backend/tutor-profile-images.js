const multer = require('multer');

const MAX_IMAGE_BYTES = 5 * 1024 * 1024;

function createTutorProfileImageHandlers(pool, storage) {
    const upload = multer({
        storage: multer.memoryStorage(),
        limits: { fileSize: MAX_IMAGE_BYTES, files: 1, fields: 0 },
    }).single('image');

    function uploadMiddleware(req, res, next) {
        if (req.auth?.role !== 'tutor') {
            return res.status(403).json({
                success: false,
                message: 'Only tutor accounts can upload profile images.',
            });
        }

        upload(req, res, (error) => {
            if (!error) return next();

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
    }

    async function uploadImage(req, res) {
        if (req.auth.role !== 'tutor') {
            return res.status(403).json({
                success: false,
                message: 'Only tutor accounts can upload profile images.',
            });
        }

        if (!req.file || !req.file.buffer) {
            return res.status(400).json({
                success: false,
                message: 'An image file is required.',
            });
        }

        const userId = Number(req.auth.sub);
        let newKey;

        try {
            const existing = await pool.query(
                `SELECT id, profile_image_key
                 FROM tutors
                 WHERE user_id = $1
                 LIMIT 1`,
                [userId]
            );

            if (existing.rows.length === 0) {
                return res.status(404).json({
                    success: false,
                    message: 'Please create your tutor profile first.',
                });
            }

            newKey = await storage.save(req.file.buffer);
            const updated = await pool.query(
                `UPDATE tutors
                 SET profile_image_key = $1
                 WHERE id = $2 AND user_id = $3
                 RETURNING id, profile_image_key`,
                [newKey, existing.rows[0].id, userId]
            );

            if (updated.rows.length === 0) {
                await storage.remove(newKey);
                return res.status(404).json({
                    success: false,
                    message: 'Tutor profile was not found.',
                });
            }

            const oldKey = existing.rows[0].profile_image_key;
            if (oldKey && oldKey !== newKey) {
                await storage.remove(oldKey).catch((error) => {
                    console.error('Could not remove replaced tutor profile image:', error.message);
                });
            }

            return res.status(200).json({
                success: true,
                profile_image_key: newKey,
                image_url: `/api/tutor-profile-images/${encodeURIComponent(newKey)}`,
            });
        } catch (error) {
            if (newKey) {
                await storage.remove(newKey).catch((cleanupError) => {
                    console.error('Could not clean up failed tutor profile image:', cleanupError.message);
                });
            }

            if (error.code === 'INVALID_IMAGE' || error.message?.includes('Input buffer')) {
                return res.status(400).json({
                    success: false,
                    message: 'The uploaded file is not a valid JPEG, PNG, or WebP image.',
                });
            }

            console.error('Tutor profile image upload failed:', error.message);
            return res.status(500).json({
                success: false,
                message: 'Could not save the profile image.',
            });
        }
    }

    async function deleteImage(req, res) {
        if (req.auth.role !== 'tutor') {
            return res.status(403).json({
                success: false,
                message: 'Only tutor accounts can remove profile images.',
            });
        }

        const userId = Number(req.auth.sub);

        try {
            const existing = await pool.query(
                `SELECT id, profile_image_key
                 FROM tutors
                 WHERE user_id = $1
                 LIMIT 1`,
                [userId]
            );

            if (existing.rows.length === 0) {
                return res.status(404).json({
                    success: false,
                    message: 'Please create your tutor profile first.',
                });
            }

            const result = await pool.query(
                `UPDATE tutors
                 SET profile_image_key = NULL
                 WHERE id = $1 AND user_id = $2
                 RETURNING id`,
                [existing.rows[0].id, userId]
            );

            if (result.rows.length === 0) {
                return res.status(404).json({
                    success: false,
                    message: 'Tutor profile was not found.',
                });
            }

            const oldKey = existing.rows[0].profile_image_key;
            if (oldKey) {
                await storage.remove(oldKey).catch((error) => {
                    console.error('Could not remove deleted tutor profile image:', error.message);
                });
            }

            return res.status(200).json({
                success: true,
                profile_image_key: null,
                image_url: null,
            });
        } catch (error) {
            console.error('Tutor profile image deletion failed:', error.message);
            return res.status(500).json({
                success: false,
                message: 'Could not remove the profile image.',
            });
        }
    }

    async function getImage(req, res) {
        const key = req.params.key;
        if (!storage.isValidKey(key)) {
            return res.status(400).json({
                success: false,
                message: 'Invalid image key.',
            });
        }

        try {
            const image = await storage.get(key);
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
            console.error('Tutor profile image retrieval failed:', error.message);
            return res.status(500).json({
                success: false,
                message: 'Could not retrieve the profile image.',
            });
        }
    }

    return { uploadMiddleware, uploadImage, deleteImage, getImage };
}

module.exports = { createTutorProfileImageHandlers, MAX_IMAGE_BYTES };

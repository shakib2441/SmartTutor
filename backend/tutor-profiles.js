function createTutorProfileHandler(pool) {
    return async function createTutorProfile(req, res) {
        try {
            const userId = Number(req.auth.sub);

            if (req.auth.role !== 'tutor') {
                return res.status(403).json({
                    success: false,
                    message: 'Only tutor accounts can create tutor profiles',
                });
            }

            const {
                subject,
                class_level,
                monthly_fee,
                education,
                experience_years,
                latitude,
                longitude,
            } = req.body;

            if (
                typeof subject !== 'string' ||
                typeof class_level !== 'string' ||
                typeof monthly_fee !== 'number' ||
                !Number.isFinite(monthly_fee) ||
                monthly_fee < 0 ||
                !Number.isInteger(monthly_fee)
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'Valid subject, class_level and monthly_fee are required',
                });
            }

            if (
                education != null &&
                (typeof education !== 'string' || education.trim().length > 150)
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'Education must be a string of up to 150 characters',
                });
            }

            if (
                experience_years != null &&
                (!Number.isInteger(experience_years) ||
                    experience_years < 0 ||
                    experience_years > 60)
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'Experience years must be between 0 and 60',
                });
            }

            const hasLatitude = latitude != null;
            const hasLongitude = longitude != null;

            if (
                hasLatitude !== hasLongitude ||
                (hasLatitude &&
                    (typeof latitude !== 'number' ||
                        !Number.isFinite(latitude) ||
                        latitude < -90 ||
                        latitude > 90)) ||
                (hasLongitude &&
                    (typeof longitude !== 'number' ||
                        !Number.isFinite(longitude) ||
                        longitude < -180 ||
                        longitude > 180))
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'Valid latitude and longitude must be provided together',
                });
            }

            const profileData = await pool.query(
                `SELECT full_name, area
                 FROM users
                 WHERE id = $1 AND role = 'tutor'`,
                [userId]
            );

            if (profileData.rows.length === 0) {
                return res.status(404).json({
                    success: false,
                    message: 'Tutor account not found',
                });
            }

            const { full_name, area } = profileData.rows[0];
            const result = await pool.query(
                `INSERT INTO tutors
                    (user_id, name, subject, class_level, location,
                     monthly_fee, education, experience_years, latitude, longitude)
                 VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
                 RETURNING id, user_id, name, subject, class_level,
                           location, monthly_fee, rating, is_available,
                           education, experience_years, intro_video_url,
                           profile_image_key, profile_image_url,
                           latitude, longitude`,
                [
                    userId,
                    full_name,
                    subject.trim(),
                    class_level.trim(),
                    area,
                    monthly_fee,
                    education?.trim() || null,
                    experience_years ?? null,
                    latitude ?? null,
                    longitude ?? null,
                ]
            );

            return res.status(201).json({
                success: true,
                message: 'Tutor profile created successfully',
                tutor: result.rows[0],
            });
        } catch (error) {
            if (error.code === '23505') {
                return res.status(409).json({
                    success: false,
                    message: 'You already have a tutor profile',
                });
            }

            console.error('Tutor profile creation failed:', error.message);
            return res.status(500).json({
                success: false,
                message: 'Failed to create tutor profile',
            });
        }
    };
}

module.exports = { createTutorProfileHandler };

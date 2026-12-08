function createTutorSearchHandler(pool) {
    const sortOrders = new Map([
        ['rating_desc', 't.rating DESC, t.id ASC'],
        ['fee_asc', 't.monthly_fee ASC, t.id ASC'],
        ['fee_desc', 't.monthly_fee DESC, t.id ASC'],
        ['newest', 't.created_at DESC NULLS LAST, t.id ASC'],
    ]);

    return async function searchTutors(req, res) {
        try {
            const {
                class_level,
                subject,
                location,
                min_fee,
                max_fee,
                min_rating,
                sort = 'rating_desc',
                mode: requestedMode,
                available_only = 'true',
                page = '1',
                limit = '10',
            } = req.query;

            const parseText = (value, maxLength) => {
                if (value === undefined) {
                    return undefined;
                }

                if (typeof value !== 'string') {
                    return NaN;
                }

                const text = value.trim();
                if (!text || Array.from(text).length > maxLength) {
                    return NaN;
                }

                return text;
            };

            const classLevel = parseText(class_level, 30);
            const subjectFilter = parseText(subject, 100);
            const locationFilter = parseText(location, 100);

            if (class_level !== undefined && typeof classLevel !== 'string') {
                return res.status(400).json({
                    success: false,
                    message:
                        'class_level must be a non-empty string of at most 30 characters',
                });
            }

            if (subject !== undefined && typeof subjectFilter !== 'string') {
                return res.status(400).json({
                    success: false,
                    message: 'subject must be a non-empty string of at most 100 characters',
                });
            }

            if (location !== undefined && typeof locationFilter !== 'string') {
                return res.status(400).json({
                    success: false,
                    message:
                        'location must be a non-empty string of at most 100 characters',
                });
            }

            const orderBy =
                typeof sort === 'string' ? sortOrders.get(sort) : undefined;
            if (!orderBy) {
                return res.status(400).json({
                    success: false,
                    message:
                        'sort must be rating_desc, fee_asc, fee_desc, or newest',
                });
            }

            const modeValuesByFilter = new Map([
                ['online', ['online', 'both']],
                ['offline', ['home', 'offline', 'both']],
                ['both', ['online', 'home', 'offline', 'both']],
            ]);
            const mode =
                typeof requestedMode === 'string'
                    ? requestedMode.trim().toLowerCase()
                    : undefined;
            const modeValues =
                mode === undefined ? undefined : modeValuesByFilter.get(mode);

            if (
                requestedMode !== undefined &&
                (typeof requestedMode !== 'string' || !modeValues)
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'mode must be online, offline, or both',
                });
            }

            if (
                typeof available_only !== 'string' ||
                !['true', 'false'].includes(available_only.trim().toLowerCase())
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'available_only must be true or false',
                });
            }
            const availableOnly = available_only.trim().toLowerCase() === 'true';

            const parseFee = (value) => {
                if (value === undefined) {
                    return undefined;
                }

                if (
                    typeof value !== 'string' ||
                    !/^-?(?:\d+(?:\.\d*)?|\.\d+)$/.test(value.trim())
                ) {
                    return NaN;
                }

                const fee = Number(value);
                return Number.isFinite(fee) && fee >= 0 ? fee : NaN;
            };

            const minFee = parseFee(min_fee);
            const maxFee = parseFee(max_fee);
            const minRating = (() => {
                if (min_rating === undefined) {
                    return undefined;
                }

                if (
                    typeof min_rating !== 'string' ||
                    !/^(?:\d+(?:\.\d*)?|\.\d+)$/.test(min_rating.trim())
                ) {
                    return NaN;
                }

                const rating = Number(min_rating);
                return Number.isFinite(rating) && rating <= 5 ? rating : NaN;
            })();

            if (min_fee !== undefined && !Number.isFinite(minFee)) {
                return res.status(400).json({
                    success: false,
                    message: 'min_fee must be a non-negative number',
                });
            }

            if (max_fee !== undefined && !Number.isFinite(maxFee)) {
                return res.status(400).json({
                    success: false,
                    message: 'max_fee must be a non-negative number',
                });
            }

            if (min_rating !== undefined && !Number.isFinite(minRating)) {
                return res.status(400).json({
                    success: false,
                    message: 'min_rating must be a number between 0 and 5',
                });
            }

            if (
                minFee !== undefined &&
                maxFee !== undefined &&
                minFee > maxFee
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'min_fee must not be greater than max_fee',
                });
            }

            const parsePositiveInteger = (value) => {
                if (typeof value !== 'string' || !/^\d+$/.test(value)) {
                    return NaN;
                }

                const parsed = Number(value);
                return Number.isSafeInteger(parsed) ? parsed : NaN;
            };
            const pageNumber = parsePositiveInteger(page);
            const pageSize = parsePositiveInteger(limit);
            const offset = (pageNumber - 1) * pageSize;

            if (
                !Number.isSafeInteger(pageNumber) ||
                !Number.isSafeInteger(pageSize) ||
                pageNumber < 1 ||
                pageSize < 1 ||
                pageSize > 50 ||
                !Number.isSafeInteger(offset)
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'page must be positive; limit must be between 1 and 50',
                });
            }

            const conditions = [];
            const values = [];

            if (availableOnly) {
                conditions.push('t.is_available = TRUE');
            }

            if (classLevel !== undefined) {
                values.push(classLevel);
                conditions.push(
                    `EXISTS (
                        SELECT 1
                        FROM unnest(string_to_array(t.class_level, ',')) AS tutor_class_level(value)
                        WHERE LOWER(TRIM(tutor_class_level.value)) = LOWER($${values.length})
                    )`
                );
            }

            if (subjectFilter !== undefined) {
                values.push(subjectFilter);
                conditions.push(
                    `EXISTS (
                        SELECT 1
                        FROM unnest(string_to_array(t.subject, ',')) AS tutor_subject(value)
                        WHERE LOWER(TRIM(tutor_subject.value)) = LOWER($${values.length})
                    )`
                );
            }

            if (locationFilter !== undefined) {
                values.push(locationFilter);
                conditions.push(`t.location ILIKE $${values.length}`);
            }

            if (minFee !== undefined) {
                values.push(minFee);
                conditions.push(`t.monthly_fee >= $${values.length}`);
            }

            if (maxFee !== undefined) {
                values.push(maxFee);
                conditions.push(`t.monthly_fee <= $${values.length}`);
            }

            if (minRating !== undefined && minRating > 0) {
                values.push(minRating);
                conditions.push(`t.rating >= $${values.length}`);
            }

            if (modeValues) {
                values.push(modeValues);
                conditions.push(
                    `LOWER(TRIM(u.teaching_mode)) = ANY($${values.length}::text[])`
                );
            }

            const whereClause = conditions.length
                ? conditions.join(' AND ')
                : 'TRUE';

            const countResult = await pool.query(
                `SELECT COUNT(*)::int AS total
                 FROM tutors t
                 LEFT JOIN users u ON u.id = t.user_id
                 WHERE ${whereClause}`,
                values
            );

            const total = countResult.rows[0].total;
            const queryValues = [...values, pageSize, offset];
            const result = await pool.query(
                `SELECT
                    t.id,
                    t.name,
                    t.subject,
                    t.class_level,
                    t.location,
                    t.monthly_fee,
                    t.rating,
                    t.is_available,
                    t.education,
                    t.experience_years,
                    t.bio,
                    t.intro_video_url,
                    t.profile_image_key,
                    t.profile_image_url,
                    t.latitude,
                    t.longitude,
                    u.teaching_mode,
                    (
                        SELECT COUNT(*)::int
                        FROM tutor_ratings tr
                        WHERE tr.tutor_id = t.id
                    ) AS review_count
                 FROM tutors t
                 LEFT JOIN users u ON u.id = t.user_id
                 WHERE ${whereClause}
                 ORDER BY ${orderBy}
                 LIMIT $${values.length + 1}
                 OFFSET $${values.length + 2}`,
                queryValues
            );

            return res.json({
                success: true,
                filters: {
                    class_level: classLevel ?? null,
                    subject: subjectFilter ?? null,
                    location: locationFilter ?? null,
                    min_fee: minFee === undefined ? null : minFee,
                    max_fee: maxFee === undefined ? null : maxFee,
                    min_rating: minRating === undefined ? null : minRating,
                    sort,
                    mode: mode ?? null,
                    available_only: availableOnly,
                },
                pagination: {
                    page: pageNumber,
                    limit: pageSize,
                    total,
                    totalPages: Math.ceil(total / pageSize),
                },
                tutors: result.rows,
            });
        } catch (error) {
            console.error('Tutor search failed:', error.message);

            return res.status(500).json({
                success: false,
                message: 'Failed to search tutors',
            });
        }
    };
}

module.exports = { createTutorSearchHandler };

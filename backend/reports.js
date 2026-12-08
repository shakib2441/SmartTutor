const PDFDocument = require('pdfkit');

const PAGE_SIZE = 250;
const PAGE_MARGIN = 34;
const FOOTER_SPACE = 20;

const TUTOR_COLUMNS = [
    { label: 'Tutor', width: 62, value: (row) => row.name },
    { label: 'Subject', width: 66, value: (row) => row.subject },
    { label: 'Class', width: 50, value: (row) => row.class_level },
    { label: 'Education', width: 87, value: (row) => row.education },
    { label: 'Experience', width: 54, value: (row) => row.experience_years == null ? '—' : `${row.experience_years} years` },
    { label: 'Location', width: 78, value: (row) => row.location },
    { label: 'Monthly fee', width: 65, value: (row) => row.monthly_fee == null ? '—' : `BDT ${Number(row.monthly_fee).toLocaleString('en-US')}` },
    {
        label: 'Availability',
        width: 65,
        value: (row) => row.is_available == null
            ? 'Unspecified'
            : row.is_available ? 'Available' : 'Unavailable',
    },
];

const STUDENT_COLUMNS = [
    { label: 'Name', width: 85, value: (row) => row.full_name },
    { label: 'Email', width: 180, value: (row) => row.email },
    { label: 'Username', width: 95, value: (row) => row.username || '—' },
    { label: 'Registered', width: 167, value: (row) => formatDateTime(row.created_at) },
];

const BOOKING_COLUMNS = [
    { label: 'Booking', width: 55, value: (row) => `#${row.id}` },
    { label: 'Student', width: 88, value: (row) => row.student_name },
    { label: 'Tutor', width: 88, value: (row) => row.tutor_name },
    { label: 'Subject', width: 68, value: (row) => row.subject },
    { label: 'Date', width: 72, value: (row) => formatDate(row.requested_date) },
    { label: 'Time', width: 65, value: (row) => row.requested_time },
    { label: 'Status', width: 91, value: (row) => row.status },
];

const SUMMARY_COLUMNS = [
    { label: 'Month', width: 180, value: (row) => formatMonth(row.month) },
    { label: 'Booking status', width: 180, value: (row) => row.status },
    {
        label: 'Total bookings',
        width: 167,
        value: (row) => BigInt(String(row.total)).toLocaleString('en-US'),
    },
];

function createReportHandlers(pool) {
    return {
        async tutors(req, res) {
            const userId = authenticatedUserId(req, res);
            if (userId == null) return;
            const role = req.auth.role;
            if (!['student', 'tutor'].includes(role)) {
                return forbidden(res);
            }

            const fetchPage = role === 'tutor'
                ? (afterId, limit) => pool.query(
                    `SELECT t.id, t.name, t.subject, t.class_level, t.education,
                            t.experience_years, t.location, t.monthly_fee,
                            t.is_available
                     FROM tutors t
                     JOIN users owner ON owner.id = t.user_id AND owner.role = 'tutor'
                     WHERE t.user_id = $1 AND t.id > $2
                     ORDER BY t.id
                     LIMIT $3`,
                    [userId, afterId, limit]
                ).then((result) => result.rows)
                : (afterId, limit) => pool.query(
                    `SELECT t.id, t.name, t.subject, t.class_level, t.education,
                            t.experience_years, t.location, t.monthly_fee,
                            t.is_available
                     FROM tutors t
                     JOIN users owner ON owner.id = t.user_id AND owner.role = 'tutor'
                     WHERE t.is_available IS TRUE
                       AND t.id > $1
                       AND EXISTS (
                           SELECT 1 FROM users viewer
                           WHERE viewer.id = $2 AND viewer.role = 'student'
                       )
                     ORDER BY t.id
                     LIMIT $3`,
                    [afterId, userId, limit]
                ).then((result) => result.rows);

            return renderPagedReport(req, res, {
                title: 'Tutor Report',
                filename: 'smarttutor-tutors.pdf',
                columns: TUTOR_COLUMNS,
                fetchPage,
                cursorOf: (row) => row.id,
            });
        },

        async student(req, res) {
            const userId = authenticatedUserId(req, res);
            if (userId == null) return;
            if (req.auth.role !== 'student') {
                return forbidden(res);
            }

            let result;
            try {
                result = await pool.query(
                    `SELECT full_name, email, username, created_at
                     FROM users
                     WHERE id = $1 AND role = 'student'`,
                    [userId]
                );
            } catch (error) {
                return databaseFailure(res, 'Student report query failed:', error);
            }
            if (!result.rows.length) {
                return res.status(404).json({
                    success: false,
                    message: 'Student record not found.',
                });
            }

            return renderPagedReport(req, res, {
                title: 'Student Report',
                filename: 'smarttutor-student.pdf',
                columns: STUDENT_COLUMNS,
                fetchPage: async () => result.rows,
                cursorOf: () => null,
            });
        },

        async bookings(req, res) {
            const userId = authenticatedUserId(req, res);
            if (userId == null) return;
            const role = req.auth.role;
            if (!['student', 'tutor'].includes(role)) {
                return forbidden(res);
            }

            const ownerPredicate = role === 'student'
                ? 'b.student_user_id = $2'
                : 't.user_id = $2';
            const fetchPage = async (afterId, limit) => {
                const result = await pool.query(
                    `SELECT b.id, b.subject, b.requested_date, b.requested_time,
                            b.status, s.full_name AS student_name,
                            t.name AS tutor_name
                     FROM bookings b
                     JOIN users s ON s.id = b.student_user_id AND s.role = 'student'
                     JOIN tutors t ON t.id = b.tutor_id
                     JOIN users owner ON owner.id = t.user_id AND owner.role = 'tutor'
                     WHERE b.id > $1 AND ${ownerPredicate}
                     ORDER BY b.id
                     LIMIT $3`,
                    [afterId, userId, limit]
                );
                return result.rows;
            };

            return renderPagedReport(req, res, {
                title: 'Booking Report',
                filename: 'smarttutor-bookings.pdf',
                columns: BOOKING_COLUMNS,
                fetchPage,
                cursorOf: (row) => row.id,
            });
        },

        async monthlyBookings(req, res) {
            const userId = authenticatedUserId(req, res);
            if (userId == null) return;
            const role = req.auth.role;
            if (!['student', 'tutor'].includes(role)) {
                return forbidden(res);
            }

            const joins = role === 'student'
                ? `JOIN users scope_user
                     ON scope_user.id = b.student_user_id
                    AND scope_user.role = 'student'`
                : `JOIN tutors scope_tutor ON scope_tutor.id = b.tutor_id
                   JOIN users scope_user
                     ON scope_user.id = scope_tutor.user_id
                    AND scope_user.role = 'tutor'`;
            const ownerPredicate = role === 'student'
                ? 'b.student_user_id = $1'
                : 'scope_tutor.user_id = $1';
            const fetchPage = async (cursor, limit) => {
                const result = await pool.query(
                    `WITH grouped AS (
                        SELECT date_trunc(
                                   'month',
                                   b.created_at AT TIME ZONE 'UTC'
                               )::date AS month,
                                b.status,
                                COUNT(*)::bigint AS total
                         FROM bookings b
                         ${joins}
                         WHERE ${ownerPredicate}
                         GROUP BY 1, 2
                     )
                     SELECT month, status, total
                     FROM grouped
                     WHERE $2::date IS NULL
                        OR (month, status) > ($2::date, $3::text)
                     ORDER BY month, status
                     LIMIT $4`,
                    [userId, cursor?.month ?? null, cursor?.status ?? null, limit]
                );
                return result.rows;
            };

            return renderPagedReport(req, res, {
                title: 'Monthly Booking Summary',
                filename: 'smarttutor-monthly-bookings.pdf',
                columns: SUMMARY_COLUMNS,
                fetchPage,
                cursorOf: (row) => ({ month: row.month, status: row.status }),
            });
        },
    };
}

async function renderPagedReport(req, res, {
    title,
    filename,
    columns,
    fetchPage,
    cursorOf,
}) {
    let rows;
    try {
        rows = await fetchPage(0, PAGE_SIZE);
    } catch (error) {
        return databaseFailure(res, `${title} query failed:`, error);
    }

    const doc = new PDFDocument({
        size: 'A4',
        margin: PAGE_MARGIN,
        info: { Title: `SmartTutor - ${title}`, Creator: 'SmartTutor' },
    });
    let pageNumber = 1;
    doc.on('pageAdded', () => {
        pageNumber += 1;
        drawFooter(doc, pageNumber);
    });
    doc.on('error', (error) => {
        console.error(`${title} PDF generation failed:`, error.message);
        if (!res.destroyed) res.destroy(error);
    });
    res.once('close', () => {
        if (!res.writableEnded) doc.destroy();
    });

    res.status(200);
    res.setHeader('Content-Type', 'application/pdf');
    res.setHeader('Content-Disposition', `inline; filename="${filename}"`);
    res.setHeader('Cache-Control', 'private, no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    doc.pipe(res);

    drawFooter(doc, pageNumber);
    drawHeading(doc, title);
    drawTableHeader(doc, columns);

    let renderedRows = 0;
    let cursor = 0;
    try {
        while (rows.length) {
            for (const row of rows) {
                drawDataRow(doc, columns, row);
                renderedRows += 1;
                cursor = cursorOf(row);
            }
            if (!await waitForResponseDrain(res)) {
                doc.destroy();
                return;
            }
            if (rows.length < PAGE_SIZE || cursor == null) break;
            rows = await fetchPage(cursor, PAGE_SIZE);
            if (res.destroyed) {
                doc.destroy();
                return;
            }
        }
        if (!renderedRows) {
            doc.font('Helvetica').fontSize(10).fillColor('#52616B');
            doc.text('No records found for this report.', PAGE_MARGIN, doc.y + 10);
        }
        doc.end();
    } catch (error) {
        console.error(`${title} PDF generation failed:`, error.message);
        doc.destroy(error);
    }
}

function waitForResponseDrain(res) {
    if (res.destroyed || res.writableEnded) return Promise.resolve(false);
    if (!res.writableNeedDrain) return Promise.resolve(true);
    return new Promise((resolve, reject) => {
        const cleanup = () => {
            res.removeListener('drain', onDrain);
            res.removeListener('close', onClose);
            res.removeListener('error', onError);
        };
        const onDrain = () => {
            cleanup();
            resolve(true);
        };
        const onClose = () => {
            cleanup();
            resolve(false);
        };
        const onError = (error) => {
            cleanup();
            reject(error);
        };
        res.once('drain', onDrain);
        res.once('close', onClose);
        res.once('error', onError);
    });
}

function drawHeading(doc, title) {
    doc.font('Helvetica-Bold').fontSize(20).fillColor('#14566B');
    doc.text('SmartTutor');
    doc.moveDown(0.25);
    doc.fontSize(15).fillColor('#20323C').text(title);
    doc.font('Helvetica').fontSize(9).fillColor('#64737C');
    doc.text(`Generated: ${new Date().toISOString().slice(0, 10)}`);
    doc.moveDown(1);
}

function drawTableHeader(doc, columns) {
    drawTableRow(doc, columns, columns.map((column) => column.label), true);
}

function drawDataRow(doc, columns, row) {
    const values = columns.map((column) => displayValue(column.value(row)));
    const fontSize = 7.5;
    doc.font('Helvetica').fontSize(fontSize);
    const heights = values.map((value, index) => doc.heightOfString(value, {
        width: columns[index].width - 10,
        lineGap: 1,
    }));
    const height = Math.max(20, ...heights) + 10;
    const contentBottom = doc.page.height - doc.page.margins.bottom - FOOTER_SPACE;
    if (doc.y + height > contentBottom) {
        doc.addPage();
        drawTableHeader(doc, columns);
    }
    drawTableRow(doc, columns, values, false, height);
}

function drawTableRow(doc, columns, values, isHeader, rowHeight) {
    const fontSize = isHeader ? 7.5 : 7.5;
    doc.font(isHeader ? 'Helvetica-Bold' : 'Helvetica').fontSize(fontSize);
    const measuredHeight = Math.max(
        20,
        ...values.map((value, index) => doc.heightOfString(displayValue(value), {
            width: columns[index].width - 10,
            lineGap: 1,
        }))
    ) + 10;
    const height = rowHeight ?? measuredHeight;
    const xStart = PAGE_MARGIN;
    const y = doc.y;
    const fill = isHeader ? '#14566B' : '#FFFFFF';
    const textColor = isHeader ? '#FFFFFF' : '#26343B';
    const totalWidth = columns.reduce((sum, column) => sum + column.width, 0);

    doc.save();
    doc.fillColor(fill).rect(xStart, y, totalWidth, height).fill();
    let x = xStart;
    columns.forEach((column, index) => {
        doc.lineWidth(0.4).strokeColor('#CFD9DE')
            .rect(x, y, column.width, height).stroke();
        doc.fillColor(textColor)
            .font(isHeader ? 'Helvetica-Bold' : 'Helvetica')
            .fontSize(fontSize)
            .text(displayValue(values[index]), x + 5, y + 5, {
                width: column.width - 10,
                lineGap: 1,
            });
        x += column.width;
    });
    doc.restore();
    doc.y = y + height;
}

function drawFooter(doc, pageNumber) {
    const previousY = doc.y;
    doc.save();
    doc.font('Helvetica').fontSize(8).fillColor('#64737C');
    doc.text(`Page ${pageNumber}`, 0, doc.page.height - PAGE_MARGIN - 12, {
        width: doc.page.width,
        align: 'center',
    });
    doc.restore();
    doc.y = previousY;
}

function displayValue(value) {
    if (value == null || value === '') return '—';
    return String(value).replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, ' ');
}

function formatDate(value) {
    const date = value instanceof Date ? value : new Date(`${value}T00:00:00Z`);
    return Number.isNaN(date.getTime())
        ? displayValue(value)
        : date.toISOString().slice(0, 10);
}

function formatDateTime(value) {
    const date = value instanceof Date ? value : new Date(value);
    return Number.isNaN(date.getTime())
        ? displayValue(value)
        : date.toISOString().slice(0, 10);
}

function formatMonth(value) {
    const date = value instanceof Date ? value : new Date(`${value}T00:00:00Z`);
    if (Number.isNaN(date.getTime())) return displayValue(value);
    return date.toLocaleDateString('en-US', {
        month: 'long',
        year: 'numeric',
        timeZone: 'UTC',
    });
}

function authenticatedUserId(req, res) {
    const userId = Number(req.auth?.sub);
    if (!Number.isSafeInteger(userId) || userId < 1) {
        res.status(401).json({
            success: false,
            message: 'Invalid authentication token.',
        });
        return null;
    }
    return userId;
}

function forbidden(res) {
    return res.status(403).json({
        success: false,
        message: 'This account cannot access the requested report.',
    });
}

function databaseFailure(res, prefix, error) {
    console.error(prefix, error.message);
    return res.status(500).json({
        success: false,
        message: 'Could not generate the requested report.',
    });
}

module.exports = { createReportHandlers };

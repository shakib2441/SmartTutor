const jwt = require('jsonwebtoken');

function requireAuth(req, res, next) {
    const authHeader = req.headers.authorization;
    if (typeof authHeader !== 'string' || !authHeader.startsWith('Bearer ')) {
        return res.status(401).json({ success: false, message: 'Authentication token is required' });
    }
    const token = authHeader.slice(7).trim();
    if (!token) return res.status(401).json({ success: false, message: 'Authentication token is required' });
    if (!process.env.JWT_SECRET) {
        return res.status(500).json({ success: false, message: 'Authentication service is not configured' });
    }
    try {
        const decoded = jwt.verify(token, process.env.JWT_SECRET, { issuer: 'smarttutor-api', audience: 'smarttutor-app' });
        if (
            typeof decoded === 'string' ||
            !decoded.sub ||
            !Number.isSafeInteger(Number(decoded.sub)) ||
            Number(decoded.sub) < 1
        ) {
            return res.status(401).json({ success: false, message: 'Invalid authentication token' });
        }
        req.auth = decoded;
        return next();
    } catch (error) {
        return res.status(401).json({
            success: false,
            message: error.name === 'TokenExpiredError' ? 'Authentication token has expired' : 'Invalid authentication token',
        });
    }
}

module.exports = { requireAuth };

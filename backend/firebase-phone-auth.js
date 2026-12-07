const {
    applicationDefault,
    cert,
    getApps,
    initializeApp,
} = require('firebase-admin/app');
const { getAuth } = require('firebase-admin/auth');
const { normalizePhone } = require('./phone-numbers');

class FirebaseAdminConfigurationError extends Error {
    constructor(message) {
        super(message);
        this.code = 'FIREBASE_ADMIN_NOT_CONFIGURED';
    }
}
class FirebasePhoneVerificationError extends Error {}

function configuredFirebaseAuth(env) {
    if (!env.FIREBASE_PROJECT_ID) {
        throw new FirebaseAdminConfigurationError('Firebase Admin is not configured.');
    }

    try {
        const options = { projectId: env.FIREBASE_PROJECT_ID };
        const hasClientEmail = Boolean(env.FIREBASE_CLIENT_EMAIL);
        const hasPrivateKey = Boolean(env.FIREBASE_PRIVATE_KEY);
        if (hasClientEmail !== hasPrivateKey) {
            throw new FirebaseAdminConfigurationError(
                'Both Firebase service account credential fields are required.',
            );
        }
        if (hasClientEmail) {
            options.credential = cert({
                projectId: env.FIREBASE_PROJECT_ID,
                clientEmail: env.FIREBASE_CLIENT_EMAIL,
                privateKey: env.FIREBASE_PRIVATE_KEY.replace(/\\n/g, '\n'),
            });
        } else {
            options.credential = applicationDefault();
        }

        const appName = 'smarttutor-registration';
        const app = getApps().find((candidate) => candidate.name === appName) ||
            initializeApp(options, appName);
        return getAuth(app);
    } catch (error) {
        if (error instanceof FirebaseAdminConfigurationError) throw error;
        throw new FirebaseAdminConfigurationError(
            'Firebase Admin credentials are unavailable.',
        );
    }
}

function createFirebasePhoneTokenVerifier({
    env = process.env,
    auth,
} = {}) {
    return async function verifyFirebasePhoneToken(idToken) {
        if (typeof idToken !== 'string' || !idToken.trim()) {
            throw new FirebasePhoneVerificationError(
                'A Firebase phone verification token is required.',
            );
        }

        const firebaseAuth = auth || configuredFirebaseAuth(env);
        let decoded;
        try {
            decoded = await firebaseAuth.verifyIdToken(idToken.trim(), true);
        } catch (error) {
            if (error.code === 'app/invalid-credential') {
                throw new FirebaseAdminConfigurationError(
                    'Firebase Admin credentials are unavailable.',
                );
            }
            throw new FirebasePhoneVerificationError(
                'Firebase phone verification failed.',
            );
        }

        const phone = normalizePhone(decoded.phone_number);
        if (!phone) {
            throw new FirebasePhoneVerificationError(
                'The Firebase token has no valid verified phone number.',
            );
        }
        return phone.e164;
    };
}

module.exports = {
    FirebaseAdminConfigurationError,
    FirebasePhoneVerificationError,
    createFirebasePhoneTokenVerifier,
};

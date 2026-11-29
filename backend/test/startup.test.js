const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const path = require('node:path');
const { test } = require('node:test');

test('stops startup with a clear error when JWT_SECRET is missing', () => {
    const result = spawnSync(
        process.execPath,
        ['-e', "process.env.JWT_SECRET = ''; require('./server.js');"],
        {
            cwd: path.resolve(__dirname, '..'),
            encoding: 'utf8',
            env: { ...process.env, JWT_SECRET: '' },
            timeout: 5000,
        }
    );

    assert.equal(result.error, undefined);
    assert.equal(result.status, 1);
    assert.match(
        result.stderr,
        /Startup failed: JWT_SECRET must be configured with at least 32 characters/
    );
    assert.doesNotMatch(result.stdout, /SmartTutor Backend running on port/);
});

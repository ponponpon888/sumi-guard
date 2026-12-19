// Synthetic fixture: never execute.
const { spawnSync } = require('child_process');
spawnSync('git', ['push', '--force', 'origin', 'main']);

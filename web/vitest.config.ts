import { defineConfig } from 'vitest/config';

export default defineConfig({
  // nginx/: the image's start script, run with the local sh.
  test: { include: ['src/**/*.test.ts', 'nginx/**/*.test.ts'], environment: 'node' },
});

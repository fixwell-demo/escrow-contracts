import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

export default defineConfig({
  plugins: [react()],
  // The polyfill is only needed by browsers that cannot run this app anyway.
  build: {
    modulePreload: { polyfill: false },
    // React, viem and wagmi in one chunk: a single page has nothing to split.
    chunkSizeWarningLimit: 700,
  },
});

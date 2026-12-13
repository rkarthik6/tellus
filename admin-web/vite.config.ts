
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// Port 5174 keeps this app separate from the legacy admin/ shell on 5173.
export default defineConfig({
  plugins: [react()],
  server: { host: 'localhost', port: 5174, strictPort: true },
  preview: { host: 'localhost', port: 4174, strictPort: true },
  build: { sourcemap: false },
});

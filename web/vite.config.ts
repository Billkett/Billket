import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

// https://vite.dev/config/
export default defineConfig({
  plugins: [react()],
  // Report maths lives in backend/src/reportlib so the server and the web build the same figures.
  server: { fs: { allow: ['..'] } },
})

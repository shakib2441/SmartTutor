import { defineConfig, loadEnv } from 'vite';

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), '');
  const apiProxy = {
    '/api': {
      target: env.SMARTTUTOR_API_PROXY || 'http://127.0.0.1:3000',
      changeOrigin: true,
    },
  };

  return {
    server: { proxy: apiProxy },
    preview: { proxy: apiProxy },
  };
});

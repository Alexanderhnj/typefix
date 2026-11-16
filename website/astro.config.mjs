import { defineConfig } from 'astro/config';
import react from '@astrojs/react';
import sitemap from '@astrojs/sitemap';
import tailwindcss from '@tailwindcss/vite';

export default defineConfig({
  // GitHub Pages: https://alexanderhnj.github.io/typefix/. With a custom domain later, set `site` to it and drop `base`.
  site: 'https://alexanderhnj.github.io',
  base: '/typefix',
  integrations: [react(), sitemap()],
  vite: { plugins: [tailwindcss()] },
  build: { assets: 'assets' },
});

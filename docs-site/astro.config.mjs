import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import starlightLlmsTxt from 'starlight-llms-txt';

export default defineConfig({
  site: 'https://szcast-docs.vercel.app',
  output: 'static',
  integrations: [
    starlight({
      title: 'szcast Docs',
      description: 'User manual for szcast, a free native macOS launcher with local dictation and Raycast extensions.',
      logo: {
        src: './src/assets/icon.png',
        alt: 'szcast app icon',
      },
      favicon: '/favicon.png',
      social: [
        {
          icon: 'github',
          label: 'GitHub',
          href: 'https://github.com/sauravsz/szcast',
        },
      ],
      head: [
        {
          tag: 'meta',
          attrs: {
            property: 'og:image',
            content: 'https://szcast-docs.vercel.app/og-card.jpg',
          },
        },
        {
          tag: 'link',
          attrs: {
            rel: 'apple-touch-icon',
            href: '/apple-touch-icon.png',
          },
        },
        {
          tag: 'link',
          attrs: {
            rel: 'preconnect',
            href: 'https://fonts.googleapis.com',
          },
        },
        {
          tag: 'link',
          attrs: {
            rel: 'preconnect',
            href: 'https://fonts.gstatic.com',
            crossorigin: '',
          },
        },
        {
          tag: 'link',
          attrs: {
            rel: 'stylesheet',
            href: 'https://fonts.googleapis.com/css2?family=Plus+Jakarta+Sans:wght@400;500;600;700;800&display=swap',
          },
        },
      ],
      customCss: ['./src/styles/custom.css'],
      plugins: [
        starlightLlmsTxt({
          projectName: 'szcast',
          description:
            'User documentation for szcast, an open-source native macOS launcher with offline dictation, notes, clipboard history, window layouts, and Raycast extension support.',
        }),
      ],
      sidebar: [
        {
          label: 'Start Here',
          items: [
            { label: 'Overview', slug: 'index' },
            { label: 'Quickstart', slug: 'getting-started/quickstart' },
            { label: 'Install & First Launch', slug: 'getting-started/install' },
            { label: 'Permissions Explained', slug: 'getting-started/permissions' },
            { label: 'Gatekeeper Help', slug: 'getting-started/gatekeeper' },
            { label: 'Keyboard Shortcuts', slug: 'getting-started/shortcuts' },
          ],
        },
        {
          label: 'Core Features',
          items: [
            { label: 'Core Features Overview', slug: 'features' },
            { label: 'Clipboard & Snippets', slug: 'features/clipboard-and-snippets' },
            { label: 'Contextual Completion', slug: 'features/completion' },
            { label: 'Notes & Window Management', slug: 'features/notes-and-windows' },
            { label: 'Calculator, Emoji, Quicklinks & Files', slug: 'features/calculator-emoji-quicklinks' },
          ],
        },
        {
          label: 'Dictation',
          items: [
            { label: 'Dictation Overview', slug: 'dictation' },
            { label: 'Cleanup Modes & Dictionary', slug: 'dictation/cleanup-and-dictionary' },
          ],
        },
        {
          label: 'AI, Automation & Tools',
          items: [
            { label: 'AI Chat, Quick Actions & MCP', slug: 'extended/ai-and-mcp' },
            { label: 'Workflows, Commands & Shortcuts', slug: 'extended/automation' },
            { label: 'Raycast Extensions', slug: 'extended/extensions' },
            { label: 'Calendar, Display, Focus & Utilities', slug: 'extended/utilities-and-tools' },
            { label: 'Bitwarden & Browser Link', slug: 'extended/bitwarden-and-browser-link' },
          ],
        },
        {
          label: 'Migration Guides',
          items: [
            { label: 'Migrate from Raycast', slug: 'guides/migrate-from-raycast' },
            { label: 'Migrate from Alfred', slug: 'guides/migrate-from-alfred' },
          ],
        },
        {
          label: 'Privacy & Reference',
          items: [
            { label: 'Privacy & Usage Count', slug: 'privacy' },
            { label: 'How szcast Compares', slug: 'compare' },
            { label: 'Deep Links', slug: 'reference/deep-links' },
            { label: 'Settings Map (35 Tabs)', slug: 'reference/settings-map' },
            { label: 'Changelog & Releases', slug: 'reference/changelog' },
          ],
        },
      ],
    }),
  ],
});

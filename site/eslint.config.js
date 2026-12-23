import js from '@eslint/js';
import globals from 'globals';
import react from 'eslint-plugin-react';
import jsxA11y from 'eslint-plugin-jsx-a11y';
import prettier from 'eslint-config-prettier';

export default [
  { ignores: ['dist/', 'public/'] },
  js.configs.recommended,
  react.configs.flat.recommended,
  react.configs.flat['jsx-runtime'],
  jsxA11y.flatConfigs.recommended,
  prettier,
  {
    files: ['**/*.{js,jsx}'],
    languageOptions: {
      parserOptions: { ecmaFeatures: { jsx: true } },
      globals: { ...globals.node },
    },
    settings: { react: { version: 'detect' } },
    // React 19 ignores propTypes, and the components run once, at build time
    rules: { 'react/prop-types': 'off' },
  },
  {
    files: ['src/client/**/*.js', 'tests/client.test.js'],
    languageOptions: { globals: { ...globals.browser } },
  },
];

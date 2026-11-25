import { createHighlighterCore } from 'shiki/core';
import { createJavaScriptRegexEngine } from 'shiki/engine/javascript';
import { bundledLanguages } from 'shiki/langs';
import githubDarkHighContrast from 'shiki/themes/github-dark-high-contrast.mjs';
import githubDark from 'shiki/themes/github-dark.mjs';
import githubLightHighContrast from 'shiki/themes/github-light-high-contrast.mjs';
import githubLight from 'shiki/themes/github-light.mjs';

let highlighter: ReturnType<typeof createHighlighterCore> | undefined;

export async function highlightCode(text: string, language: string) {
  if (!Object.hasOwn(bundledLanguages, language)) return undefined;

  const grammar = bundledLanguages[language as keyof typeof bundledLanguages];
  const instance = await (highlighter ??= createHighlighterCore({
    engine: createJavaScriptRegexEngine(),
    langs: [],
    themes: [
      githubLight,
      githubDark,
      githubLightHighContrast,
      githubDarkHighContrast,
    ],
  }));
  const firstUse = !instance.getLoadedLanguages().includes(language);
  await instance.loadLanguage(grammar);
  const options = {
    lang: language,
    themes: {
      light: 'github-light',
      dark: 'github-dark',
      'light-high': 'github-light-high-contrast',
      'dark-high': 'github-dark-high-contrast',
    },
    defaultColor: false as const,
    tokenizeMaxLineLength: 2_000,
    tokenizeTimeLimit: 10,
  };
  if (firstUse) {
    // Compile the first grammar rules before the per-line budget starts.
    const firstLine = text
      .slice(0, 256)
      .split(/\r\n?|\n/)
      .find((line) => line.trim());
    if (firstLine)
      instance.codeToTokens(firstLine, { ...options, tokenizeTimeLimit: 30 });
  }
  return instance.codeToTokens(text, options).tokens;
}

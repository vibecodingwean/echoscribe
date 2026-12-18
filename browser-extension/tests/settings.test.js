import { describe, expect, it } from 'vitest';
import { defaultSettings, maskApiKey, normalizeSettings, publicSettings } from '../src/shared/settings.js';

describe('defaultSettings', () => {
  it('uses a cloud provider with a known model and no API key', () => {
    const settings = defaultSettings();
    expect(settings.provider).toBe('openai');
    expect(settings.models.openai).toBeTruthy();
    expect(settings.apiKeys).toEqual({ openai: '', anthropic: '', gemini: '', xai: '' });
    expect(settings.targetLanguage).toBe('auto');
  });
});

describe('normalizeSettings', () => {
  it('merges partial persisted values without losing provider defaults', () => {
    const settings = normalizeSettings({
      provider: 'anthropic',
      models: { anthropic: 'claude-custom' },
      apiKeys: { anthropic: 'user-secret' }
    });
    expect(settings.provider).toBe('anthropic');
    expect(settings.models.anthropic).toBe('claude-custom');
    expect(settings.models.openai).toBeTruthy();
    expect(settings.apiKeys.anthropic).toBe('user-secret');
    expect(settings.apiKeys.gemini).toBe('');
  });

  it('rejects unsupported providers and invalid language codes', () => {
    expect(normalizeSettings({ provider: 'other', targetLanguage: 'english' })).toMatchObject({
      provider: 'openai', targetLanguage: 'auto'
    });
  });

  it('migrates retained Gemini Fast defaults to 3.8 Flash', () => {
    const settings = normalizeSettings({
      provider: 'gemini',
      models: { gemini: 'gemini-3.6-flash' }
    });
    expect(settings.models.gemini).toBe('gemini-3.8-flash');
    expect(normalizeSettings({ models: { gemini: 'gemini-4-argon' } }).models.gemini).toBe('gemini-4-carbon');
  });

  it('migrates retained xAI Pro defaults to Grok 4.7', () => {
    const settings = normalizeSettings({
      provider: 'xai',
      models: { xai: 'grok-4.5' }
    });
    expect(settings.models.xai).toBe('grok-4.7');
    expect(normalizeSettings({ models: { xai: 'grok-4.6' } }).models.xai).toBe('grok-4.7');
  });

  it('migrates retained OpenAI Pro defaults to GPT-6.3 Astra', () => {
    const settings = normalizeSettings({
      provider: 'openai',
      models: { openai: 'gpt-5.6-sol' }
    });
    expect(settings.models.openai).toBe('gpt-6.3-astra');
  });

  it('keeps OpenAI aliases when they are saved for other providers', () => {
    const settings = normalizeSettings({
      provider: 'openai',
      models: { openai: 'gpt-6-astra', anthropic: 'gpt-6-astra', gemini: 'gpt-5.6-sol', xai: 'gpt-5.6-terra' }
    });
    expect(settings.models).toMatchObject({
      openai: 'gpt-6.3-astra', anthropic: 'gpt-6-astra', gemini: 'gpt-5.6-sol', xai: 'gpt-5.6-terra'
    });
  });

  it('migrates retained Fast and Anthropic Pro choices while preserving custom choices', () => {
    expect(normalizeSettings({ models: { openai: 'gpt-5.6-terra' } }).models.openai).toBe('gpt-6-luna');
    expect(normalizeSettings({ models: { openai: 'gpt-6-astra' } }).models.openai).toBe('gpt-6.3-astra');
    expect(normalizeSettings({ models: { openai: 'gpt-6.2-astra' } }).models.openai).toBe('gpt-6.3-astra');
    expect(normalizeSettings({ models: { openai: 'gpt-user-choice' } }).models.openai).toBe('gpt-user-choice');
    expect(normalizeSettings({ models: { anthropic: 'claude-sonnet-5' } }).models.anthropic).toBe('claude-haiku-5-5');
    expect(normalizeSettings({ models: { anthropic: 'claude-sonnet-5-5' } }).models.anthropic).toBe('claude-haiku-5-5');
    expect(normalizeSettings({ models: { anthropic: 'claude-user-choice' } }).models.anthropic).toBe('claude-user-choice');
    expect(normalizeSettings({ models: { anthropic: 'claude-opus-5' } }).models.anthropic).toBe('claude-opus-5-5');
  });

  it('trims free-entry model names and bounds custom prompts', () => {
    const settings = normalizeSettings({
      models: { xai: '  grok-user-choice  ' },
      customPrompt: `  ${'x'.repeat(30_000)}  `
    });
    expect(settings.models.xai).toBe('grok-user-choice');
    expect(settings.customPrompt.length).toBe(20_000);
  });
});

describe('publicSettings', () => {
  it('reports key presence without exposing any credential value', () => {
    const visible = publicSettings(normalizeSettings({ apiKeys: { openai: 'private-key' } }));
    expect(visible).not.toHaveProperty('apiKeys');
    expect(visible.configuredProviders).toEqual({ openai: true, anthropic: false, gemini: false, xai: false });
    expect(JSON.stringify(visible)).not.toContain('private-key');
  });
});

describe('maskApiKey', () => {
  it('never exposes a complete stored key', () => {
    expect(maskApiKey('sk-example-sensitive-1234')).toBe('••••••1234');
    expect(maskApiKey('tiny')).toBe('••••');
    expect(maskApiKey('')).toBe('');
  });
});

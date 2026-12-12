// Do not publish a production form with missing public verification settings.
if (process.env.CONTEXT === 'production') {
  for (const name of ['VITE_TURNSTILE_SITE_KEY', 'VITE_FORMS_TURNSTILE_SITE_KEY']) {
    const id = process.env[name]?.trim();
    if (!id || !/^0x[A-Za-z0-9_-]{16,}$/.test(id))
      throw Error('Missing or invalid production setting ' + name);
  }
  if (process.env.VITE_FORMS_TURNSTILE_SITE_KEY.trim() === process.env.VITE_TURNSTILE_SITE_KEY.trim())
    throw Error('Use the dedicated booking and inquiry widget.');
  if (process.env.VITE_DEMO_MODE === 'true') throw Error('Demo mode cannot be published.');
}

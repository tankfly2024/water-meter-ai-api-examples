// Public, quota-limited demo credential, deliberately readable in source and UI.
// Build settings may override it. Never embed a personal or administrator key.
const demoApiKey = String.fromEnvironment('WATERMETER_DEMO_API_KEY', defaultValue: 'wm_demo111111111');
const demoKeyLabel = String.fromEnvironment('WATERMETER_DEMO_LABEL', defaultValue: 'Demo 111');

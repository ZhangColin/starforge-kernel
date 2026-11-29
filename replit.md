# Replit setup

## Run the application

Use the **Start application** workflow. It runs:

```sh
npm run start:replit
```

This builds the Vite frontend, then starts the Hono API and serves the built web app from one process on `0.0.0.0:5000`.

The core workflow can run without external API keys by using the project's local adapters. Browser-based distribution automation is disabled on Replit because those workers depend on local Windows/PowerShell browser profiles.

The public Replit URL uses Clerk authentication. All `/api` routes require a signed-in user; only the randomized `/ref/:file` reference-image endpoint and the sign-in/landing pages are public.

## Runtime

- Node.js 22
- Python 3.12
- FFmpeg and FFprobe are supplied by the Replit environment
- Local app data is stored outside the code checkout at `/home/runner/starforge-data`, as required by the project's production safety checks

To use real AI providers, configure the relevant provider credentials in the app or as Replit secrets. Do not commit credentials to the repository.
// Global self-hosted configuration for the renovate workflow. Every
// repository in scope inherits it, and a repository may add its own Renovate
// file to override it.
//
// The platform token writes only to the repository being updated. Lookups of
// GitHub sources use the read-only RENOVATE_LOOKUP_TOKEN instead.
const lookupToken = process.env.RENOVATE_LOOKUP_TOKEN;
// Release notes come through github-changelog. Presets from other
// repositories would use the platform token; no repository extends one.
const githubLookups = [
  'git-refs',
  'git-tags',
  'github-changelog',
  'github-releases',
  'github-release-attachments',
  'github-tags',
  'go',
];

// The App of a public run is installed on public repositories only, so it
// cannot read the private Copier templates. A public run leaves them to each
// repository's daily Template check.
const publicRun = process.env.RENOVATE_VISIBILITY === 'public';

// Shared annotation prefix for `{#- renovate: datasource=... depName=... -#}`
// or `# renovate: ...` lines in Copier template files. Split across separate
// matchStrings below so no single RE2 regex repeats a named capture group.
const templateAnnotation =
  '(?:\\{#-?|#)\\s*renovate:\\s*datasource=(?<datasource>[^\\s]+?)\\s+depName=(?<depName>[^\\s]+?)(?:\\s+(?:lookupName|packageName)=(?<packageName>[^\\s]+?))?(?:\\s+versioning=(?<versioning>[^\\s]+?))?(?:\\s+extractVersion=(?<extractVersion>[^\\s]+?))?(?:\\s+registryUrl=(?<registryUrl>[^\\s]+?))?\\s*(?:-?#\\})?\\r?\\n\\s*';

module.exports = {
  platform: 'github',
  onboarding: false,
  // Tools come from mise on the runner (mise.toml beside this file).
  binarySource: 'global',
  repositoryCache: 'enabled',
  // Supply-chain cooldown aligned with Cargo's cargo_min_publish_age (3 days).
  // First-party victor-software-house packages override this to null below.
  minimumReleaseAge: '3 days',
  internalChecksFilter: 'strict',
  hostRules: lookupToken
    ? githubLookups.map((hostType) => ({ hostType, matchHost: 'github.com', token: lookupToken }))
    : [],
  requireConfig: 'optional',
  extends: [
    'config:recommended',
    ':disableDependencyDashboard',
    ':timezone(America/Sao_Paulo)',
    'customManagers:githubActionsVersions',
    'customManagers:dockerfileVersions',
  ],
  customManagers: [
    {
      // Matches `# renovate: checksum=sha256 depName=owner/repo` above an
      // ARG/ENV *_VERSION and BuildKit `ADD --checksum=sha256:<hex>` pair in
      // any Dockerfile or Containerfile, updating version and SHA-256 together.
      customType: 'regex',
      managerFilePatterns: [
        '**/[Dd]ockerfile*',
        '**/[Cc]ontainerfile*',
        '**/*.[Dd]ockerfile*',
        '**/*.[Cc]ontainerfile*',
      ],
      matchStrings: [
        '# renovate: checksum=sha256 depName=(?<depName>[^\\s]+?)(?: (?:lookupName|packageName)=(?<packageName>[^\\s]+?))?(?: versioning=(?<versioning>[^\\s]+?))?(?: extractVersion=(?<extractVersion>[^\\s]+?))?(?: registryUrl=(?<registryUrl>[^\\s]+?))?\\s+(?:ENV|ARG)\\s+[A-Za-z0-9_]+?_VERSION[ =]["\']?(?<currentValue>[^\\s"\']+)["\']?\\s+ADD\\s+--checksum=sha256:(?<currentDigest>[a-f0-9]{64})\\s',
      ],
      datasourceTemplate: 'github-release-attachments',
    },
    {
      // Matches `{#- renovate: datasource=... depName=... -#}` or `# renovate: ...`
      // annotations in Copier template files (Jinja `set`, TOML tool pins, and
      // `copier.yml` default versions).
      customType: 'regex',
      managerFilePatterns: [
        'includes/pins.jinja',
        'includes/**/mise.toml.jinja',
        'template/**/*mise.dev.toml*.jinja',
        'copier.yml',
      ],
      matchStrings: [
        `${templateAnnotation}\\{%-?\\s*set\\s+[A-Za-z0-9_]+\\s*=\\s*"(?<currentValue>[^"]+)"\\s*-?%\\}`,
        `${templateAnnotation}(?:"[^"]+"|[A-Za-z0-9_.-]+)\\s*=\\s*"(?<currentValue>[^"]+)"`,
        `${templateAnnotation}default:\\s*"(?<currentValue>[^"]+)"`,
      ],
    },
    {
      // Matches GitHub Actions commit+tag pins declared in `includes/pins.jinja`,
      // such as `{%- set checkout = "actions/checkout@<sha> # v7.0.1" -%}`.
      customType: 'regex',
      managerFilePatterns: ['includes/pins.jinja'],
      matchStrings: [
        '\\{%-?\\s*set\\s+[A-Za-z0-9_]+\\s*=\\s*"(?<depName>[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(?:/[^@"]+)?@(?<currentDigest>[a-f0-9]{40})\\s+#\\s+(?<currentValue>v?[^\\s"]+)"\\s*-?%\\}',
      ],
      datasourceTemplate: 'github-tags',
    },
    {
      // Matches a `{#- renovate: tag-commit depName=... -#}` pair of
      // `*_commit` and `*_version` Jinja variables in `includes/pins.jinja`.
      customType: 'regex',
      managerFilePatterns: ['includes/pins.jinja'],
      matchStrings: [
        '\\{#-?\\s*renovate:\\s*tag-commit\\s+depName=(?<depName>[^\\s]+?)\\s*-?#\\}\\r?\\n\\{%-?\\s*set\\s+[A-Za-z0-9_]+_commit\\s*=\\s*"(?<currentDigest>[a-f0-9]{40})"\\s*-?%\\}\\r?\\n\\{%-?\\s*set\\s+[A-Za-z0-9_]+_version\\s*=\\s*"(?<currentValue>v?[^\\s"]+)"\\s*-?%\\}',
      ],
      datasourceTemplate: 'github-tags',
    },
    {
      // Matches `{#- renovate: checksum=sha256 depName=... -#}` above a GitHub
      // release asset URL and its `*_sha256` variable in `includes/pins.jinja`.
      customType: 'regex',
      managerFilePatterns: ['includes/pins.jinja'],
      matchStrings: [
        '\\{#-?\\s*renovate:\\s*checksum=sha256\\s+depName=(?<depName>[^\\s]+?)\\s*-?#\\}\\r?\\n\\{%-?\\s*set\\s+[A-Za-z0-9_]+\\s*=\\s*"https://github\\.com/[^/]+/[^/]+/releases/download/(?<currentValue>[^/]+)/[^"]+"\\s*-?%\\}\\r?\\n\\{%-?\\s*set\\s+[A-Za-z0-9_]+_sha256\\s*=\\s*"(?<currentDigest>[a-f0-9]{64})"\\s*-?%\\}',
      ],
      datasourceTemplate: 'github-release-attachments',
    },
    {
      // Matches `{#- renovate: git-commit depName=... branch=<branch> -#}`
      // above a 40-hex commit SHA variable in `includes/pins.jinja`.
      customType: 'regex',
      managerFilePatterns: ['includes/pins.jinja'],
      matchStrings: [
        '\\{#-?\\s*renovate:\\s*git-commit\\s+depName=(?<depName>[^\\s]+?)\\s+branch=(?<currentValue>[^\\s]+?)\\s*-?#\\}\\r?\\n\\{%-?\\s*set\\s+[A-Za-z0-9_]+_commit\\s*=\\s*"(?<currentDigest>[a-f0-9]{40})"\\s*-?%\\}',
      ],
      datasourceTemplate: 'git-refs',
    },
    {
      // Matches pinned npm package versions inside Jinja `package.json.jinja`
      // templates (where Jinja control tags prevent the built-in npm manager
      // from parsing the file as strict JSON). Uses RE2-safe syntax; `"version"`
      // is excluded in `packageRules` below.
      customType: 'regex',
      managerFilePatterns: ['includes/*/package.json.jinja'],
      matchStrings: [
        '"(?<depName>(?:@[a-z0-9-~][a-z0-9-._~]*/)?[a-z0-9-~][a-z0-9-._~]*)":\\s*"(?<currentValue>\\d+\\.\\d+\\.\\d+(?:-[0-9A-Za-z.-]+)?)"',
      ],
      datasourceTemplate: 'npm',
    },
  ],
  // The caller workflow's cron schedule and manual dispatches control when
  // Renovate runs. Keeping a second internal schedule window here caused runs
  // delayed by GitHub Actions past Monday 09:00 America/Sao_Paulo to skip
  // every update as awaiting schedule.
  rebaseWhen: 'conflicted',
  draftPR: true,
  automerge: false,
  platformAutomerge: false,
  dependencyDashboard: { enabled: false },
  packageRules: [
    // First-party org tools and packages ship without waiting 3 days.
    {
      matchPackageNames: ['/^victor-software-house\\//', '/^@victor-software-house\\//'],
      minimumReleaseAge: null,
    },
    {
      matchDatasources: ['git-refs'],
      minimumReleaseAge: null,
    },
    { matchManagers: ['github-actions'], groupName: 'GitHub Actions' },
    { matchManagers: ['mise'], groupName: 'mise tools' },
    { matchManagers: ['cargo'], groupName: 'Cargo dependencies' },
    { matchManagers: ['bun', 'npm'], groupName: 'npm dependencies' },
    {
      matchManagers: ['custom.regex'],
      matchFileNames: ['includes/**', 'template/**', 'copier.yml'],
      groupName: 'Template pins',
    },
    // Skip the package's own `"version": "0.0.0"` field and private GitHub
    // Packages scopes (which need packages: read on the Renovate App).
    {
      matchManagers: ['custom.regex'],
      matchFileNames: ['includes/*/package.json.jinja'],
      matchPackageNames: ['version', '/^@victor-software-house\\//'],
      enabled: false,
    },
    // Refreshing flake.lock needs nix, which the ubuntu-slim runner lacks.
    // nix-config's own update policy covers its flake inputs.
    { matchManagers: ['nix'], enabled: false },
    ...(publicRun ? [{ matchManagers: ['copier'], enabled: false }] : []),
  ],
};

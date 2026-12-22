# Company Pulse (Template)

Copy this file to `COMPANY_PULSE.md`, fill in your own details, and keep it on the host.
`COMPANY_PULSE.md` is gitignored and must never be committed.

## Founder & Identity

- Founder: {{FOUNDER_NAME}}
- Organization: {{ORG_NAME}}
- GitHub: {{GITHUB_ORG}}
- OpenCode home: {{OPENCODE_HOME}}
- Workspace root: {{WORKSPACE_ROOT}}

## Active Products & Infrastructure

- {{PROJECT_NAME}}: <product summary, stack, status, location>
- Server: {{SERVER_HOST}}: <services, ports, MCP count, backup policy>

## Isolation Rule

- Every new standalone product MUST live in its own directory under {{WORKSPACE_ROOT}}
  and be created with `new-lab-project <slug>`.

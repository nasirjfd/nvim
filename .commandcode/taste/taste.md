# Taste

## Workflow

- When delegating implementation work to an agent, expects it to stay strictly inside the assigned files (no git operations, no edits to other files) and to run only focused tests — full-suite/integration runs are handled by the user. Confidence: 0.55
- Spawns narrow read-only review subagents ("do not edit anything", "report quickly") that only surface findings/anchors, with the actual implementation and wiring kept for the user. Confidence: 0.5

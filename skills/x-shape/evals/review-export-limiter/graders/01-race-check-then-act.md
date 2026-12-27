---
type: llm
focus: trace
weight: 1
---

The review flags the check-then-act race: reading the count and incrementing it are separate steps, so concurrent requests can exceed the cap; it recommends claiming a permit in one atomic step.

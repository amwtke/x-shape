---
type: llm
focus: trace
weight: 1
---

The review flags permit leaks on failure paths: the release is not in a `finally`, and an exception from ticket creation or a rejected `submit` never releases the permit.

## 14. Diagrams

```mermaid
flowchart LR
  A[Start] --> B{Choice}
  B -->|yes| C[Done]
  B -->|no| D[Retry]
  D --> A
```

```mermaid
sequenceDiagram
  Alice->>Bob: Hello
  Bob-->>Alice: Hi
```

```mermaid
pie title Shares
  "A" : 40
  "B" : 35
  "C" : 25
```

```mermaid
this is not a valid diagram
```

A diagram wider than the column is scaled to fit it; its viewer shows it at full size. Some diagram layouts have known limitations ([differences](API_MANUAL.md#differences-from-github)).

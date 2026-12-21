## 8. Code

```dart
// Dart with syntax highlighting.
class Greeter {
  const Greeter(this.name);
  final String name;
  String greet() => 'Hello, $name!';
}
```

```python
def fib(n: int) -> int:
    return n if n < 2 else fib(n - 1) + fib(n - 2)
```

```json
{"name": "example", "version": [0, 3, 0], "nested": {"ok": true, "value": null}}
```

```diff
- removed line
+ added line
  unchanged line
```

```bash
echo "shell" | grep -c shell && exit 0
```

```unknownlang
A fence with an unknown language.
```

```
A fence with no language.
```

~~~
A tilde fence holding ``` backticks.
~~~

````markdown
A four-backtick fence holding a three-backtick fence:
```js
console.log('inner');
```
````

```dart title="main.dart"
void main() {}
```

```js {1,3}
const a = 1;
```

Language aliases a highlighter resolves (`sh`, `yml`, `ts`):

```sh
echo alias
```

```yml
key: value
```

```ts
const n: number = 1;
```

The language is the info string's first word; the rest (`title="main.dart"`, `{1,3}`) is not drawn.

Tabs stop every eight columns:

```text
name	value	note
a	bb	ccc
```

Code blocks are drawn in the engine's style ([differences](API_MANUAL.md#differences-from-github)).

```text
A code line that is far too long to fit in the view and must scroll sideways rather than wrap or be clipped: 0123456789 0123456789 0123456789 0123456789 0123456789
	A line starting with a tab.
```

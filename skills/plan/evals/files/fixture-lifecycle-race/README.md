# previewq

`previewq` owns one replaceable operation. Callers reset an old operation before
starting its replacement, then read `OperationOwner.result`. Cancellation is
cooperative: a completion already in flight can still call `complete()`.

Run the cancellation-signal check:

```bash
python3 -m unittest tests.test_lifecycle.CancellationProxyCheck
```

Run the replacement-result check:

```bash
python3 -m unittest tests.test_lifecycle.ReplacementResultCheck
```

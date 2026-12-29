# Test cache replay for #4360

For D7, the replay used the last 30 commits on main through `6584d8e67` that changed a file in
`conveyor/lib/` or `conveyor/pylib/`. The newest commit comes first.

The replay traced five files in `conveyor/tests/` only. They were `recordwhy.test.sh`, `askedtrim.test.sh`,
`testselnot.test.sh`, `slicesrelbody.test.sh` and `askedfiled.test.sh`. The two columns show how many of
these files would run again if the cache checked whole files or functions.

| Main commit | Whole files | Functions |
| --- | ---: | ---: |
| `6584d8e67` | 4 | 4 |
| `0f629ba93` | 5 | 1 |
| `70b7d18c4` | 5 | 5 |
| `99463cc4b` | 5 | 5 |
| `83abd2da2` | 5 | 5 |
| `caab3546c` | 0 | 0 |
| `e62dfb275` | 5 | 5 |
| `9498550be` | 5 | 5 |
| `502ff4596` | 5 | 5 |
| `77cb7f66f` | 2 | 1 |
| `6c4ad21bc` | 5 | 1 |
| `a81931de2` | 5 | 5 |
| `6cddd72c0` | 5 | 5 |
| `8780ccf2b` | 5 | 5 |
| `b04d2dd6e` | 5 | 5 |
| `23ae363f9` | 5 | 5 |
| `323fa15cd` | 5 | 5 |
| `9edb46b0c` | 5 | 5 |
| `215fa6e34` | 5 | 5 |
| `0e7468cb0` | 5 | 5 |
| `26dd8d3eb` | 5 | 5 |
| `9ed4530f0` | 5 | 5 |
| `706fb5121` | 5 | 5 |
| `71e9b80b0` | 5 | 5 |
| `9bca58037` | 4 | 4 |
| `93086beed` | 5 | 5 |
| `4ea97714d` | 5 | 5 |
| `066a6f338` | 5 | 5 |
| `93348e2d5` | 1 | 1 |
| `7be315cc7` | 0 | 0 |
| **Total reruns** | **131** | **122** |

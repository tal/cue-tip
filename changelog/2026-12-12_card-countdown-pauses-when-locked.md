# Response card countdown pauses while the Mac is locked

- The **Keep Response Cards On Screen** countdown stops when the screen locks and picks up where it left off after unlocking. Before, cards expired behind the lock screen and were gone on return.
- A response that arrives while the Mac is locked gets its full time after unlocking.
- Sleep pauses the countdown too. Closing the lid can deliver the lock notification only after waking, which would otherwise count the whole sleep.
- New `UnlockedClock` measures the time. The "3 min ago" age on a card still uses real time.

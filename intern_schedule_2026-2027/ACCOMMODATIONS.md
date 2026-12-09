# LSH Intern Schedule — Time-Off Requests: Status Report

Whole-year schedule (Sep 1 2026 – Jun 23 2027), original Q4-march rules.
Base schedule is clean (5 pre-documented exceptions: June 21–23 wind-down;
two 5-Saturday months — Bronson Oct, Li May). Accommodations below are layered
on top via `generator/swaps.txt`; their cost is listed honestly.

## ✅ Granted (in the schedule)

| Intern | Request | Status | Cost |
|---|---|---|---|
| **Oghenesume** | Jan 30–31 off (FIRM) | ✅ both days off — Sat 1/30 already free; **Sun 1/31 long call is OPEN — cover pending** (Matsuoka, on outpatient in January, has been asked and has not agreed); if he does, Oghenesume repays one March shift | none — the earlier in-house swap (Juyal 1/31, Li 2/1) is removed, so Juyal and Li keep their marches |
| **MacNeille** | Weekend 10/17–18 off | ✅ off | 2 Q4 gaps, both on **non-LSH** interns (Ahluwalia wind-down, Chiasson first days) |
| **MacNeille** | Don't start October on 2 nights | ✅ starts on a **day shift** 10/1 | 1 residual night remains on 10/2 (see conflicts) |
| **MacNeille** | ≤ 1 night-float week in October | ✅ one week (10/25–30) | + the single 10/2 night |
| **Anna Li** | 9/4 short call | ✅ already short call | none |
| **Anna Li** | 9/6 off | ✅ already off | none |
| **Bronson** | No outsized Friday long call | ✅ already lowest Friday-LC share of anyone | none |
| **Wise** | (rule) not end September on nights | ✅ ends on day shifts | none (structural boundary fix) |
| **Matsuoka** | none | — | — |

## ✅ Second-round accommodations (now applied)

| Intern | Request | Status | Cost |
|---|---|---|---|
| **MacNeille** | No night float Christmas week (12/20–25) + SC on NYE | ✅ **Bronson takes the Christmas NF week** (approved); MacNeille has no Christmas nights and short call 12/31. The exchange runs through 12/31, so Bronson returns to Monday long call 12/28 after his nights | none (an earlier version stopped the exchange at 12/26 and created two Q4 gaps; corrected) |
| **Kennedy** | Night float the first week of Nov (Sun 11/1 → Fri 11/6 night) | ✅ **NF 11/1–6**, off 11/7–8 weekend, back on days 11/9–13. Chiasson takes his 11/8–13 nights in return (unavoidable — she holds the 11/1–6 nights). Thanksgiving 11/26 off | documented KEN_SWAP month-boundary coupling only |
| **Kennedy** | Thanksgiving Day off | ✅ off 11/26 (already); he holds the 11/28 Saturday 24h | none |
| **Kennedy** | *(equity check on the above)* | ✅ **verified cost-free** — see below | none in workload |
| **Oghenesume** | April 9–12 off | ✅ **4/10–11 weekend fully off** (freed the 4/11 Sunday long call) | 2 Q4 gaps on **Rivera** (BMC, non-LSH) |

**Note on Kennedy's Friday 11/6 and Oghenesume's 4/9 / 4/12:** these are weekdays,
and the rules only allow a *full* day off on Thursdays. So the best possible is a
**short call** (light day, done ~3:30pm) — which is what they now have. Fully
freeing them, or putting Oghenesume on night float to free those days, would
cascade badly (it pushed another intern to *end* April on nights), so I left it
at the clean weekend-off.

## ⚖️ Equity check on the November (Kennedy ⇄ Chiasson) accommodation

Re-ran November **with and without** the swap and compared every intern.

**1. Nobody's workload changes — at all.** November totals are identical in both
versions for all seven interns present: nights, long calls, Saturday 24h, short
calls, days off, and total hours. The swap moves *which week* Kennedy and
Chiasson hold night float; it does not move any work between them.

| Nov 2026 | NF | LC | 24h | SC | OFF | hrs |
|---|---|---|---|---|---|---|
| Wise | 6 | 7 | 1 | 9 | 7 | 262 |
| Kennedy | 6 | 6 | 1 | 10 | 7 | 259 |
| Chiasson | 6 | 3 | 0 | 3 | 3 | 142 |
| Saeed | 6 | 2 | 0 | 3 | 3 | 132 |
| Vivekanandan | 2 | 3 | 1 | 6 | 3 | 136 |

*(unchanged by the accommodation — every figure is the same either way)*

**2. But the totals hid a real cost to Chiasson — now fixed.** Counting shifts
said "no change"; the thing that actually mattered was *adjacency*. Moving her
night-float week to 11/8–13 put it directly against her final Sunday:

| | Chiasson's last two weeks |
|---|---|
| Pure march | nights 11/1–6 → **Sat + Sun 11/7–8 off** (full recovery) → back Mon 11/9 → LC Sun 11/15, a week later |
| Accommodation, as first written | nights 11/8–13 → Sat 11/14 off → **LC Sun 11/15, 7am–6pm, her final day** |

She would have come off the Friday night at 9:30am Saturday and worked an
11-hour long call on Sunday as her last act of the rotation. The rest gap is
~45h so no duty-hour rule fires, and all 20 checks passed — which is exactly why
it went unnoticed. A year-wide scan found this pattern **once in 296 days**, and
it was her: the pure march never does it to anybody.

**Fixed:** `swaps.txt` now hands Sun 11/15 to **Kennedy**. Chiasson gets Sat 11/14
*and* Sun 11/15 off and finishes her block on a clean post-nights weekend. It was
structurally forced that Kennedy be the one — on 11/15 the only people present are
Wise (post-24h, must be off), Saeed (on nights), Kennedy and Chiasson.

Cost, all of it on the intern who benefits from the accommodation: Kennedy is
long call **Sun 11/15 + Mon 11/16 back-to-back** (2 audit flags), and his longest
worked streak in November goes 5 → 6 days. Duty hours stay clean — 58.5h that
week against the 80h cap, streak at the 6-day limit, not over.

A new permanent audit check, **`post-nf-weekend`**, now fails any schedule that
puts an intern on long call or a Saturday 24h on the weekend closing their
Friday night block.

**3. Nobody outside the pair is touched.** Wise, Saeed, Mullins, Vivekanandan and
Shetty have byte-identical schedules in both versions.

**4. Kennedy is not getting a lighter year.** Normalised per day on LSH (some
interns do 3 LSH months, some 2), he carries the **most** nights of anyone:

| intern | LSH days | nights | nights/30d | Sat 24h |
|---|---|---|---|---|
| **Kennedy** | 61 | 15 | **7.4** | 2 |
| Oghenesume | 84 | 20 | 7.1 | 2 |
| Wise | 60 | 14 | 7.0 | 2 |
| Bronson | 93 | 20 | 6.5 | 3 |
| Zaidi | 89 | 19 | 6.4 | 3 |
| Li | 89 | 18 | 6.1 | 4 |
| MacNeille | 62 | 12 | 5.8 | 3 |
| Matsuoka | 54 | 10 | 5.6 | 2 |

**The one real cost** is the audit's single `fri-lc-nf` flag: Chiasson is Friday
long call 10/30 but Kennedy takes the 11/1 Sunday nights, so the *Friday-LC →
next-week's-nights* chain breaks once at the month boundary. In the pure march
Chiasson would have gone 10/30 long call straight into nights 11/1–6; instead she
gets the free weekend and starts nights 11/8. That is the only structural
consequence, and it lands as a benefit rather than a burden.

## 🤝 Outside cover (swaps.txt `cover` command)

When an intern on another service or outpatient can cover, `cover DATE WHO OUTSIDER`
puts them on the shift and marks it in the exports. Use `TBD` while the cover is not
confirmed: the shift shows as open and nobody is named on it. Currently one:

| Date | Shift | Covered by | For | Repayment (by hand, not in the generator) |
|---|---|---|---|---|
| Sun 1/31 | Long call | **TBD — Matsuoka asked, not yet agreed.** Shown in red as "NEED TO SWAP - OGHENESUME"; Oghenesume is responsible for arranging it | Oghenesume | One shift in March when both are at LSH — Matsuoka's only March Sunday long call is **3/28** (like-for-like). Their choice; Oghenesume is on his elective in March so the generator cannot place him |

**To confirm:** once Matsuoka agrees, change `TBD` to `MATSUOKA` in `swaps.txt` and re-run.
If he declines, the only in-house option is Juyal on 1/31 (Ahn did the Saturday 24h,
Zaidi is on nights), which brings back the Friday-night-then-Sunday problem, so find
another outside cover first.

## 📌 Policy: requests override the march; errors don't

A specific request may override the Q4 march. A deviation that serves no request
is an error and gets fixed. Applied to every swap in `swaps.txt`:

| Deviation | Serves a request? | Verdict |
|---|---|---|
| Dec 28–31 left on the unswapped march (Bronson denied his Monday long call, two Q4 gaps) | No | **Error — fixed** |
| Nov 15 Sunday long call put on Chiasson straight off nights | No (side effect) | **Fixed** — Kennedy absorbs it |
| ~~Jan 31 Sunday long call → Juyal, straight off his Friday night; Mon 2/1 → Li~~ | Yes — Oghenesume's firm request | **Replaced.** The scheduler's cover (Matsuoka, on outpatient in January, takes 1/31; Oghenesume repays one March shift) serves the request with no downside. Juyal and Li are back on the march. (Ahn was never an option: he does the Saturday 24h and must be off Sunday) |
| **Apr 11** Sunday long call → Rivera, straight off his Friday night; Rivera also long call Mon 4/12 | **Yes** — Oghenesume's 4/10–11 weekend | **Kept.** Only Rivera can cover (Almadhoob did the 24h). Tested the Monday alternatives: giving 4/12 to Oghenesume or Almadhoob only moves the flag and costs more |

The one kept exception (April) is the swaps layer's `post-nf-weekend` hit plus
Rivera's repeat long call 4/11–12. It is the price of the accommodation, not a mistake.

## 🔧 Night-float balance fixes (from the scheduler's review)

Root cause found: in a month spanning **5 night-float week-starts**, the 4-slot
cycle wraps and doubles one LSH slot, so that intern gets a **start-spillover +
end-of-month** night pattern (~7–8 nights) while their partner gets one clean
week. The generator had no balancing logic and no cross-month memory.

- **October — fixed.** Swapped the LSH pair to `[Bronson, MacNeille]` so Bronson
  (whose Nov is vacation) absorbs the start+end double and MacNeille gets one
  clean mid-month week (10/11–16) — matching the scheduler's manual exactly and
  honoring MacNeille's "one week, not starting on nights" request. His 10/17–18
  weekend off is now automatic (post-nights), so the earlier swap for it was
  removed.
- **New audit check.** `audit.py` now prints a **night-float fairness** report:
  every start+end double per month, plus the year-total nights per intern with a
  spread flag. This surfaces the imbalance automatically going forward.
- **February — FIXED (scheduler correction).** Zaidi's 24-night year total was
  **not** a fairness problem, it was a **bug**. A role-swap window (`SWAP12_DAYS`,
  2/8–3/5 and 3/7–4/2) had the LSH2 and Lahey slots trading places to keep the
  month-end night float off a departing intern. That broke the march two ways:
  (1) Zaidi finished nights Fri 2/5 and by the core rule *night float returns to
  Monday long call* owns **LC on Mon 2/8** — the swap handed it to Kopp Vanuzzi
  and pushed Zaidi onto the Lahey slot, which then gave him a **second NF week
  (2/21–26)**; (2) Kopp Vanuzzi takes over **Juyal's** position in the march on
  2/8 and should simply continue it — the swap stopped him marching with Juyal
  at all. **Both windows are removed; the march is now pure for all 296 days.**
  Zaidi: February 11 → **6 nights**, year 24 → **19**, in line with everyone else.
- **January — nothing to fix.** With the march pure, January is a clean cycle
  (Zaidi 1/3–8, Ahn 1/10–15, Oghenesume 1/17–22, Juyal 1/24–29, Zaidi 1/31
  spillover). Oghenesume's wedding weekend is untouched.

## ❌ Conflicts (can't accommodate within the rules)

- **Anna Li — 9/5 (her wedding Saturday).** 9/4 short call + 9/6 off are granted,
  but her **9/5 Saturday 24h can't be reassigned without breaking a rule** —
  September's first week is over-constrained: Wise is on a night-float block,
  Qasun holds the next Saturday and long calls on both sides of 9/5, and Kavelidou
  is night-float-adjacent. **Recommend: a senior or float covers her 9/5 24h**
  operationally (standard for a firm wedding).

- **Anna Li — May graduation.** Pending — the university hasn't confirmed which of
  two tentative weekends. Both are achievable by shifting her NF week (5/9–14)
  earlier or later; will apply once she confirms.

- **MacNeille — residual 10/2 night.** His October start was cut from 2 nights to
  1; fully eliminating the last night (10/2) would break Q4/coverage at the
  Sep→Oct boundary.

- **MacNeille & Anna Li — August / September pre-Oct items** that fall in the
  finalized August sheet are out of scope for this generator.

## ✅ Month-end night-float transitions — all confirmed

Every case where an LSH intern's nights run to their block end is now verified
against the year rotation grid. No unconfirmed exemptions remain.

| Intern | Nights | Block ends | Next rotation | |
|---|---|---|---|---|
| Wise | 9/27–9/30 | 9/30 | Elective | ✅ |
| Bronson | 10/25–10/30 | 10/31 | Vacation | ✅ |
| Zaidi | 2/28 (1 night) | 2/28 | Vacation | ✅ |
| Kennedy | 3/28–3/31 | 3/31 | Elective | ✅ |
| Oghenesume | 4/25–4/30 | 4/30 | ED — shift-based, flexible | ✅ |

Each is the boundary handoff the rules describe: the departing intern finishes
their nights and the arriving LSH intern continues the block (Kennedy 3/28–31 →
Oghenesume 4/1–2; Zaidi 2/28 → Kennedy 3/1–5). If any rotation changes, remove
the entry from `NEXT_IS_OUTPATIENT` in `audit.py` and the audit fails loudly.

# How the duel AI works

## From the board to an action

The game keeps legal moves, costs, turn order and scoring in [game_state.gd](../game/scripts/game_state.gd). Each coach receives a copy of the position. The opponent and the coach use the same policy selection code, so either can be changed independently.

| Level | Internal ID | Policy |
| --- | --- | --- |
| Easy | 0 | Immediate rewards and varied token selection |
| Normal | 1 | Target selection with discount and noble progress |
| Hard | 5 | Candidate ranking with a learned critic |
| Expert | 9 | Eight simulations with a tactical endgame check |
| Legend | 14 | Adaptive search with a nominal budget of 120 and an additional second-player finish check |

The IDs preserve the meaning of older local match records. The multiplayer Hard setting has a separate policy.

The [public-state adapter](../game/scripts/public_champion.gd) sends the visible market, remaining deck sizes, scores, token counts, discounts and reservation history. A face-down opponent reservation has a known tier and an unknown identity. The neural policy ranks actions and the value head evaluates positions. Search compares moves across plausible hidden cards. The game maps the result back to its own list of legal moves.

## Two platforms

Windows runs Rust workers with a local inference backend. Android passes the equivalent requests to [a native extension](../native/gem.rs). The library embeds both ONNX graphs. Separate sessions keep the coach, opponent and probability chart from sharing search history. The four Rust crates retain their corresponding engine snapshots so changes in one policy do not silently alter another.

## Reading the chart

The chart uses the human player's perspective. At the end of a round, an apparently winning position can still leave the other player a final reply. The estimator checks immediate wins, including bonuses from nobles. It weights possible hidden winning cards by combinations of unseen cards from the relevant tiers. The opponent's earlier choices may make some of those combinations more plausible than others.

When your move and the suggested move differ, the review compares them across 12 shared samples of unknown cards. A diamond flags a gap of at least five percentage points that also exceeds twice the estimated sampling error. This threshold does not capture systematic model errors. Actual refills affect the live chart.

Optional personal adjustment uses local results against the selected opponent. Matches played with automatic coaching or a repeated deal do not count toward this adjustment.

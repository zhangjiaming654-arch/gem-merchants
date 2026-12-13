use splendor_core::data::{CARDS, eligible_nobles};
use splendor_core::{Action, ActionSet, GOLD, NONE, Observation, Phase, Player};
use std::cmp::{Ordering, Reverse};

const WIN_SCORE: u8 = 15;
const NOBLE_POINTS: u8 = 3;
const MAX_CARD_POINTS: u8 = 5;

pub enum Decision {
    Finish(ActionSet),
    Block(ActionSet),
}

pub fn restrict(observation: &Observation, legal: &[Action]) -> Option<Decision> {
    if observation.count != 2 || observation.phase != Phase::Main || legal.len() < 2 {
        return None;
    }
    if observation.current == 1 {
        return closing_moves(observation, legal).map(Decision::Finish);
    }
    blocking_moves(observation, legal).map(Decision::Block)
}

pub fn certain_first_finish(o: &Observation, legal: &[Action]) -> Option<ActionSet> {
    if o.count != 2 || o.viewer != 0 || o.current != 0 || o.phase != Phase::Main
        || o.players[0].score + MAX_CARD_POINTS + NOBLE_POINTS < WIN_SCORE
        || legal.len() < 2
    {
        return None;
    }
    let known = o.players[0].owned | o.players[1].owned
        | card_mask(o.market)
        | card_mask(o.players.iter().flat_map(|player| player.reserved.iter().map(|hold| hold.card)));
    let mut guaranteed = ActionSet::new();
    for &action in legal {
        let (mut after, removed) = project(o, o.players[0], action);
        let eligible = eligible_nobles(o.nobles, &after.bonuses);
        after.score += NOBLE_POINTS * u8::from(eligible != 0);
        if after.score < WIN_SCORE {
            continue;
        }
        let replies = possible_reply_cards(o, known, removed);
        let first_rank = rank(after, 0);
        let beats = |nobles| beats_every_reply(o.players[1], nobles, replies, first_rank);
        let guaranteed_win = if eligible == 0 {
            beats(o.nobles)
        } else {
            (0..10).all(|id| eligible & (1 << id) == 0 || beats(o.nobles ^ (1 << id)))
        };
        if guaranteed_win {
            guaranteed.push(action);
        }
    }
    (!guaranteed.is_empty() && guaranteed.len() < legal.len()).then_some(guaranteed)
}

fn card_mask(cards: impl IntoIterator<Item = u8>) -> u128 {
    cards.into_iter().filter(|&card| card != NONE).fold(0, |mask, card| mask | (1 << card))
}

fn possible_reply_cards(o: &Observation, known: u128, removed: Option<usize>) -> u128 {
    let held = &o.players[1].reserved[..usize::from(o.reserved_counts[1])];
    let mut unknown_tiers = held.iter().filter(|hold| hold.card == NONE)
        .fold(0u8, |tiers, hold| tiers | (1 << hold.tier));
    if let Some(slot) = removed {
        let tier = slot / 4;
        if o.remaining[tier] != 0 {
            unknown_tiers |= 1 << tier;
        }
    }
    let mut replies = card_mask(o.market.iter().copied().enumerate()
        .filter(|(slot, _)| removed != Some(*slot)).map(|(_, card)| card))
        | card_mask(held.iter().map(|hold| hold.card));
    // Every unknown card from these tiers could be the one purchase in a reply.
    // Taking their union gives a bound even if they cannot all be present together.
    if unknown_tiers != 0 {
        for (id, card) in CARDS.iter().enumerate() {
            let bit = 1 << id;
            if known & bit == 0 && unknown_tiers & (1 << card.tier) != 0 {
                replies |= bit;
            }
        }
    }
    replies
}

fn beats_every_reply(rival: Player, nobles: u16, mut cards: u128, first_rank: (u8, Reverse<u8>)) -> bool {
    let can_match = |player| rank(player, noble_points(nobles, &player)) >= first_rank;
    if can_match(rival) {
        return false;
    }
    while cards != 0 {
        let id = cards.trailing_zeros() as u8;
        cards &= cards - 1;
        if affordable(&rival, id) && can_match(purchase(rival, id)) {
            return false;
        }
    }
    true
}

fn closing_moves(o: &Observation, legal: &[Action]) -> Option<ActionSet> {
    let actor = o.players[1];
    if !o.final_round && actor.score + MAX_CARD_POINTS + NOBLE_POINTS < WIN_SCORE {
        return None;
    }
    let other = rank(o.players[0], 0);
    let mut wins = ActionSet::new();
    let mut draws = ActionSet::new();
    for &action in legal {
        let (after, _) = project(o, actor, action);
        let bonus = noble_points(o.nobles, &after);
        if !o.final_round && after.score + bonus < WIN_SCORE {
            continue;
        }
        match rank(after, bonus).cmp(&other) {
            Ordering::Greater => wins.push(action),
            Ordering::Equal if o.final_round => draws.push(action),
            _ => (),
        }
    }
    let choices = if wins.is_empty() { draws } else { wins };
    (!choices.is_empty() && choices.len() < legal.len()).then_some(choices)
}

fn blocking_moves(o: &Observation, legal: &[Action]) -> Option<ActionSet> {
    let actor = o.players[0];
    let rival = o.players[1];
    if rival.score + MAX_CARD_POINTS + NOBLE_POINTS < WIN_SCORE
        || !known_winning_reply(o, rival, actor, o.nobles, None)
    {
        return None;
    }
    let mut has_safe_action = false;
    let mut kept = ActionSet::new();
    for &action in legal {
        let (mut after, removed) = project(o, actor, action);
        let eligible = eligible_nobles(o.nobles, &after.bonuses);
        let (has_defeat, has_survival) = if eligible == 0 {
            let defeat = known_winning_reply(o, rival, after, o.nobles, removed);
            (defeat, !defeat)
        } else {
            // Any eligible choice awards the same points, but the noble we
            // remove can change the opponent's publicly reachable score.
            after.score += NOBLE_POINTS;
            let mut defeat = false;
            let mut survival = false;
            for id in 0..10 {
                let mask = 1 << id;
                if eligible & mask == 0 {
                    continue;
                }
                let wins = known_winning_reply(o, rival, after, o.nobles ^ mask, removed);
                defeat |= wins;
                survival |= !wins;
            }
            (defeat, survival)
        };
        if has_survival {
            kept.push(action);
        }
        has_safe_action |= has_survival && !has_defeat;
    }
    (has_safe_action && kept.len() < legal.len()).then_some(kept)
}

fn project(o: &Observation, actor: Player, action: Action) -> (Player, Option<usize>) {
    match action {
        Action::BuyVisible(slot) => (purchase(actor, o.market[slot as usize]), Some(slot as usize)),
        Action::BuyReserved(slot) => (purchase(actor, actor.reserved[slot as usize].card), None),
        Action::ReserveVisible(slot) => (actor, Some(slot as usize)),
        _ => (actor, None),
    }
}

fn known_winning_reply(o: &Observation, rival: Player, actor: Player, nobles: u16, removed: Option<usize>) -> bool {
    let can_win = |player| {
        let bonus = noble_points(nobles, &player);
        (o.final_round || actor.score >= WIN_SCORE || player.score + bonus >= WIN_SCORE)
            && rank(player, bonus) > rank(actor, 0)
    };
    if can_win(rival) {
        return true;
    }
    let market = o.market.iter().enumerate()
        .filter(|(slot, _)| Some(*slot) != removed)
        .map(|(_, &card)| card);
    let held = rival.reserved.iter().filter(|reservation| reservation.public).map(|r| r.card);
    market.chain(held).filter(|card| *card != NONE)
        .any(|id| affordable(&rival, id) && can_win(purchase(rival, id)))
}

fn purchase(mut player: Player, id: u8) -> Player {
    let card = CARDS[id as usize];
    player.score += card.points;
    player.bonuses[card.bonus as usize] += 1;
    player.owned |= 1 << id;
    player
}

fn affordable(player: &Player, id: u8) -> bool {
    CARDS[id as usize].cost.iter().enumerate().map(|(color, &amount)| {
        amount.saturating_sub(player.bonuses[color]).saturating_sub(player.tokens[color])
    }).sum::<u8>() <= player.tokens[GOLD]
}

fn noble_points(nobles: u16, player: &Player) -> u8 {
    NOBLE_POINTS * u8::from(eligible_nobles(nobles, &player.bonuses) != 0)
}

fn rank(player: Player, bonus: u8) -> (u8, Reverse<u8>) {
    (player.score + bonus, Reverse(player.card_count()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use splendor_agents::{Agent, SimpleGreedyAgent};
    use splendor_core::{GameState, Reservation, Rng, data::NOBLES};

    #[test]
    fn market_reserve_blocks_the_only_public_finish() {
        let id = 88;
        let mut o = GameState::new(2, 27).unwrap().observe(0);
        o.market = [NONE; 12];
        o.market[0] = id;
        o.nobles = 0;
        o.players[1].score = 14;
        o.players[1].bonuses = CARDS[id as usize].cost;
        let take = Action::Take([1, 1, 1, 0, 0]);
        let reserve = Action::ReserveVisible(0);
        let Some(Decision::Block(kept)) = restrict(&o, &[take, reserve]) else {
            panic!("expected the only public block");
        };
        assert_eq!(kept.as_slice(), &[reserve]);

        o.market = [NONE; 12];
        o.players[1].reserved[0] = Reservation { card: id, tier: 2, public: false };
        assert!(restrict(&o, &[take, Action::ReserveDeck(0)]).is_none());
    }

    #[test]
    fn final_round_uses_fewest_cards_tiebreak() {
        let id = 89;
        let mut o = GameState::new(2, 36).unwrap().observe(1);
        o.current = 1;
        o.final_round = true;
        o.nobles = 0;
        o.market[0] = id;
        o.players[0].score = 15;
        o.players[0].owned = 7;
        o.players[1].score = 15 - CARDS[id as usize].points;
        o.players[1].owned = 1;
        let buy = Action::BuyVisible(0);
        let Some(Decision::Finish(kept)) = restrict(&o, &[Action::Take([1, 1, 1, 0, 0]), buy]) else {
            panic!("expected the scoring purchase");
        };
        assert_eq!(kept.as_slice(), &[buy]);
    }

    #[test]
    fn plausible_refill_and_blind_reserve_can_prevent_a_first_finish_proof() {
        let mut o = GameState::new(2, 36).unwrap().observe(0);
        o.market = [NONE; 12];
        o.market[8] = 88;
        o.remaining = [0; 3];
        o.nobles = 0;
        o.players[0].score = WIN_SCORE - CARDS[88].points;
        o.players[0].owned = 1;
        o.players[1].score = WIN_SCORE - CARDS[89].points;
        o.players[1].bonuses = CARDS[89].cost;
        let buy = Action::BuyVisible(8);
        let actions = [Action::Take([1, 1, 1, 0, 0]), buy];
        assert_eq!(certain_first_finish(&o, &actions).unwrap().as_slice(), &[buy]);

        o.remaining[2] = 1;
        assert!(certain_first_finish(&o, &actions).is_none());
        o.remaining[2] = 0;
        o.reserved_counts[1] = 1;
        o.players[1].reserved[0] = Reservation { card: NONE, tier: 2, public: false };
        assert!(certain_first_finish(&o, &actions).is_none());
    }

    #[test]
    fn the_proof_accounts_for_each_mandatory_noble_choice() {
        let mut o = GameState::new(2, 36).unwrap().observe(0);
        o.market = [NONE; 12];
        o.market[8] = 88;
        o.remaining = [0; 3];
        o.nobles = 1;
        o.players[0].score = WIN_SCORE - CARDS[88].points - NOBLE_POINTS;
        o.players[0].owned = 1;
        o.players[0].bonuses = std::array::from_fn(|color| NOBLES[0][color].max(NOBLES[1][color]));
        o.players[1].score = WIN_SCORE - NOBLE_POINTS;
        o.players[1].bonuses = NOBLES[0];
        let buy = Action::BuyVisible(8);
        let actions = [Action::Take([1, 1, 1, 0, 0]), buy];
        assert_eq!(certain_first_finish(&o, &actions).unwrap().as_slice(), &[buy]);
        o.nobles = 3;
        assert!(certain_first_finish(&o, &actions).is_none());
    }

    fn all_resolutions_win(state: &GameState, remaining: u8) -> bool {
        if let Some(outcome) = state.outcome() {
            return outcome.winners == 1;
        }
        if remaining == 0 {
            return false;
        }
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        if legal.is_empty() {
            // The Godot game advances an empty last turn, awarding any noble.
            let observation = state.observe(1);
            return observation.current == 1 && observation.final_round
                && rank(observation.players[0], 0)
                    > rank(observation.players[1], noble_points(observation.nobles, &observation.players[1]));
        }
        legal.iter().all(|&action| {
            let mut after = state.clone();
            after.apply_action(action).unwrap();
            all_resolutions_win(&after, remaining - 1)
        })
    }

    #[test]
    fn every_certified_first_finish_wins_in_exhaustive_sampled_replies() {
        let mut greedy = SimpleGreedyAgent;
        let mut rng = Rng::new(4649);
        let mut legal = ActionSet::new();
        let mut checked = 0;
        for seed in 32_712_000..32_712_096 {
            let mut game = GameState::new(2, seed).unwrap();
            for _ in 0..300 {
                if game.outcome().is_some() {
                    break;
                }
                let observation = game.observe(game.current_player());
                game.legal_actions(&mut legal);
                if legal.is_empty() {
                    break;
                }
                if let Some(certified) = certain_first_finish(&observation, &legal) {
                    for _ in 0..8 {
                        let world = observation.determinize(&mut rng).unwrap();
                        for &action in &certified {
                            let mut child = world.clone();
                            child.apply_action(action).unwrap();
                            assert!(all_resolutions_win(&child, 6), "seed {seed}, turn {}, {action:?}", observation.turns);
                            checked += 1;
                        }
                    }
                }
                let action = greedy.select_action(&observation, &legal);
                game.apply_action(action).unwrap();
            }
        }
        assert!(checked > 100, "only {checked} checked finishes");
        println!("{checked} certified first finishes checked across sampled worlds");
    }
}

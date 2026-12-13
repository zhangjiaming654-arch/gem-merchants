use splendor_agents::{Agent, StrongHeuristicAgent, environment::{Canonical, PolicyValue}, neural_search::NeuralAgent};
use splendor_core::{Action, ActionSet, GOLD, GameState, Observation, Phase, Rng, RuleError, data::CARDS};

const WORLDS: usize = 3;
const MIN_MEAN_GAIN: f64 = 0.012;

pub struct PaymentDecision {
    pub changed: Option<[u8; 6]>,
}

pub fn choose(
    evaluator: &mut NeuralAgent,
    observation: &Observation,
    action: Action,
    seed: u64,
) -> Result<Option<PaymentDecision>, RuleError> {
    if observation.final_round || observation.turns >= 123 {
        return Ok(None);
    }
    let actor = usize::from(observation.current);
    let Some((cost, default, candidates)) = shortlisted_payments(observation, action) else {
        return Ok(None);
    };
    let mut gains = [0.0; 6];
    let mut worst = [f64::INFINITY; 6];
    let mut rng = Rng::new(seed ^ u64::from(observation.turns).wrapping_mul(0x9ec6_a14b));
    for _ in 0..WORLDS {
        let mut world = observation.determinize(&mut rng)?;
        world.apply_action(action)?;
        let mut states = Vec::with_capacity(candidates.len());
        for &payment in &candidates {
            let cont = after_payment(&world, actor, payment)?;
            if cont.phase() == Phase::Terminal {
                return Ok(None);
            }
            states.push(cont.observe(actor));
        }
        let scores = <NeuralAgent as PolicyValue<Canonical>>::evaluate_batch(evaluator, &states);
        for (index, (_, value)) in scores.iter().enumerate().skip(1) {
            let delta = value - scores[0].1;
            gains[index] += delta;
            worst[index] = worst[index].min(delta);
        }
    }
    let mut best = 0;
    for index in 1..candidates.len() {
        if worst[index] >= 0.0 && gains[index] >= MIN_MEAN_GAIN * WORLDS as f64 && gains[index] > gains[best] {
            best = index;
        }
    }
    let selected = candidates[best];
    let changed = (selected != default).then(|| {
        let mut tokens = [0; 6];
        tokens[..5].copy_from_slice(&selected);
        tokens[GOLD] = cost.iter().zip(selected).map(|(&due, paid)| due - paid).sum();
        tokens
    });
    Ok(Some(PaymentDecision { changed }))
}

fn shortlisted_payments(o: &Observation, action: Action) -> Option<([u8; 5], [u8; 5], Vec<[u8; 5]>)> {
    let buyer = o.players[o.current as usize];
    let id = match action {
        Action::BuyVisible(slot) => o.market[slot as usize],
        Action::BuyReserved(slot) => buyer.reserved[slot as usize].card,
        _ => return None,
    };
    let card = CARDS[id as usize];
    let cost = std::array::from_fn(|color| card.cost[color].saturating_sub(buyer.bonuses[color]));
    let default = std::array::from_fn(|color| cost[color].min(buyer.tokens[color]));
    let mandatory_gold = cost.iter().zip(default).map(|(&due, paid)| due - paid).sum::<u8>();
    if buyer.tokens[GOLD] <= mandatory_gold {
        return None;
    }
    let mut candidates = vec![default];
    for color in 0..5 {
        // Paying one fewer colored gem can close a distinct take or a double take.
        if default[color] == 0 || !matches!(o.bank[color] + default[color], 1 | 4) {
            continue;
        }
        let mut alternative = default;
        alternative[color] -= 1;
        candidates.push(alternative);
    }
    (candidates.len() > 1).then_some((cost, default, candidates))
}

fn after_payment(state: &GameState, actor: usize, payment: [u8; 5]) -> Result<GameState, RuleError> {
    let mut game = state.clone();
    game.apply_action(Action::Pay(payment))?;
    if game.phase() == Phase::Noble {
        let mut legal = ActionSet::new();
        game.legal_actions(&mut legal);
        let noble = StrongHeuristicAgent.select_action(&game.observe(actor), &legal);
        game.apply_action(noble)?;
    }
    Ok(game)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn discretionary_gold_requires_a_bank_threshold() {
        let mut o = GameState::new(2, 9).unwrap().observe(0);
        let id = 89;
        o.market[0] = id;
        let color = CARDS[id as usize].cost.iter().position(|&amount| amount > 0).unwrap();
        o.players[0].bonuses = CARDS[id as usize].cost;
        o.players[0].bonuses[color] -= 1;
        o.players[0].tokens[color] = 1;
        o.players[0].tokens[GOLD] = 1;
        o.bank[color] = 3;
        let (_, default, candidates) = shortlisted_payments(&o, Action::BuyVisible(0)).unwrap();
        assert_eq!(default[color], 1);
        assert_eq!(candidates, vec![default, [0; 5]]);
        o.bank[color] = 2;
        assert!(shortlisted_payments(&o, Action::BuyVisible(0)).is_none());
        o.bank[color] = 0;
        assert!(shortlisted_payments(&o, Action::BuyVisible(0)).is_some());
        o.players[0].tokens[GOLD] = 0;
        assert!(shortlisted_payments(&o, Action::BuyVisible(0)).is_none());
    }

    #[test]
    fn original_rollout_uses_default_payment() {
        let mut inspected = 0;
        let mut discretionary = 0;
        for seed in 0..32 {
            let mut game = GameState::new(2, seed).unwrap();
            let mut legal = ActionSet::new();
            let mut payments = ActionSet::new();
            for _ in 0..180 {
                game.legal_actions(&mut legal);
                if legal.is_empty() { break; }
                let observation = game.observe(game.current_player());
                let buyer = observation.players[observation.current as usize];
                for &purchase in &legal {
                    let id = match purchase {
                        Action::BuyVisible(slot) => observation.market[slot as usize],
                        Action::BuyReserved(slot) => buyer.reserved[slot as usize].card,
                        _ => continue,
                    };
                    let mut paid = game.clone();
                    paid.apply_action(purchase).unwrap();
                    paid.legal_actions(&mut payments);
                    let rolled = StrongHeuristicAgent.select_action(&paid.observe(game.current_player()), &payments);
                    let default = std::array::from_fn(|color| CARDS[id as usize].cost[color]
                        .saturating_sub(buyer.bonuses[color]).min(buyer.tokens[color]));
                    assert_eq!(rolled, Action::Pay(default));
                    discretionary += usize::from(payments.len() > 1);
                    inspected += 1;
                }
                let early_reserve = if observation.turns < 4 {
                    legal.iter().copied().find(|action| matches!(action, Action::ReserveVisible(_)))
                } else {
                    None
                };
                let action = early_reserve.unwrap_or_else(|| StrongHeuristicAgent.select_action(&observation, &legal));
                game.apply_action(action).unwrap();
            }
        }
        println!("{inspected} original payments, {discretionary} with discretionary legal options");
        assert!(inspected >= 100 && discretionary >= 20);
    }
}

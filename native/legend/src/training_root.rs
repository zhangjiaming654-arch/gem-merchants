use serde_json::{Value, json};
use splendor_agents::{Agent, belief, neural, neural_search::NeuralAgent, transfer};
use splendor_core::data::CARDS;
use splendor_core::{Action, ActionSet, GameState, Observation, Rng};

use crate::{SearchPlan, round_end, search_agent};

pub fn capture(agent: &NeuralAgent, observation: &Observation, legal: &[Action]) -> Option<Value> {
    let policy = agent.policy_target()?;
    let estimates = agent.search_targets.as_ref()?;
    let context = transfer::public_context(observation);
    let mut rng = Rng::new(765_925 + u64::from(observation.turns));
    let encoded = transfer::encode(observation, &mut rng);
    let (mean, public) = belief::moments(&encoded, &context);
    let mut features = [0.0; 525];
    features[..392].copy_from_slice(&mean);
    features[392..519].copy_from_slice(&public[392..]);
    let native_indices = transfer::policy_logits(&std::array::from_fn(|index| index as f32));
    let (actions, probabilities): (Vec<_>, Vec<_>) = legal
        .iter()
        .filter_map(|action| neural::action_index(*action))
        .map(|index| (native_indices[index] as usize, policy[index]))
        .unzip();
    Some(json!({"tokens": transfer::entity_tokens(&features), "actions": actions,
        "policy": probabilities, "search_value": estimates.root_value,
        "network_value": estimates.network_value}))
}

pub fn compare(
    model: &'static transfer::Model,
    observation: &Observation,
    legal: &[Action],
    proposal: Action,
    seed: u64,
) -> Value {
    let seed = seed.wrapping_add(271_823 * (u64::from(observation.turns) + 1));
    let mut deployment = search_agent(model, seed, 8, SearchPlan::Fixed);
    let original = deployment.select_action(observation, legal);
    if original == proposal {
        return json!({"status": "agrees"});
    }
    let actions = [original, proposal];
    let Some((margins, visits)) = compare_pair(model, observation, actions, seed) else {
        return json!({"status": "pruned"});
    };
    let confirmed = visits == [[12, 12], [12, 12]] && margins.iter().all(|gap| *gap >= 0.025);
    json!({"status": if confirmed { "confirmed" } else { "uncertain" },
        "actions": action_targets(actions), "margins": margins, "visits": visits})
}

fn compare_pair(
    model: &'static transfer::Model,
    observation: &Observation,
    actions: [Action; 2],
    seed: u64,
) -> Option<([f32; 2], [[u32; 2]; 2])> {
    let [original_index, proposal_index] = actions.map(|action| neural::action_index(action).expect("main action"));
    let mut margins = [0.0; 2];
    let mut visits = [[0; 2]; 2];
    for trial in 0..2 {
        let seed = seed.wrapping_add([155_921, 247_799][trial]);
        let mut compare = search_agent(model, seed, 24, SearchPlan::Gumbel);
        compare.gumbel_max_considered = 2;
        compare.select_action(observation, &actions);
        let search = compare.search_targets.expect("main search returned targets");
        visits[trial] = [search.visits[original_index], search.visits[proposal_index]];
        let original_value = search.q[original_index]?;
        let proposal_value = search.q[proposal_index]?;
        margins[trial] = proposal_value - original_value;
    }
    // With three sampled worlds and a 24-visit two-action root, each action
    // sees each world four times. A removed action cannot form a comparison.
    Some((margins, visits))
}

fn action_targets(actions: [Action; 2]) -> [usize; 2] {
    let native_indices = transfer::policy_logits(&std::array::from_fn(|index| index as f32));
    actions.map(|action| native_indices[neural::action_index(action).expect("main action")] as usize)
}

pub fn compare_purchase_classes(
    model: &'static transfer::Model,
    observation: &Observation,
    supplied: &[Action],
    legal: &[Action],
    selected: Action,
    classes: &[Vec<usize>; 2],
    policy_seed: u64,
) -> Result<Value, Box<dyn std::error::Error>> {
    let mut options = [Vec::new(), Vec::new()];
    for (target, class) in options.iter_mut().zip(classes) {
        for &index in class {
            let action = *supplied.get(index).ok_or("training purchase index is out of range")?;
            if !matches!(action, Action::BuyVisible(_) | Action::BuyReserved(_)) {
                return Err("training purchase comparison must contain only purchases".into());
            }
            if legal.contains(&action) {
                target.push(action);
            }
        }
    }
    let Some(category) = options.iter().position(|moves| moves.contains(&selected)) else {
        return Ok(json!({"status": "other-action"}));
    };
    let alternatives = &options[1 - category];
    if alternatives.is_empty() {
        return Ok(json!({"status": "pruned"}));
    }
    let seed = policy_seed.wrapping_add(411_521 * (u64::from(observation.turns) + 1));
    let mut rank = search_agent(model, seed, 0, SearchPlan::Fixed);
    let alternative = rank.select_action(observation, alternatives);
    let actions = if category == 0 { [selected, alternative] } else { [alternative, selected] };
    let Some((margins, visits)) = compare_pair(model, observation, actions, seed) else {
        return Ok(json!({"status": "pruned"}));
    };
    let favor_points = margins.iter().all(|gap| *gap >= 0.025);
    let favor_engine = margins.iter().all(|gap| *gap <= -0.025);
    let confirmed = visits == [[12, 12], [12, 12]] && (favor_points || favor_engine);
    let ordered = if favor_engine { [actions[1], actions[0]] } else { actions };
    let ordered_margins = if favor_engine { margins.map(|value| -value) } else { margins };
    Ok(json!({"status": if confirmed { "confirmed" } else { "uncertain" },
        "actions": action_targets(ordered), "margins": ordered_margins,
        "scores_minus_engine": margins, "visits": visits,
        "selected_class": if category == 0 { "engine" } else { "scoring" },
        "preferred_class": if !confirmed { None } else if favor_points { Some("scoring") } else { Some("engine") }}))
}

fn terminal_action_class(observation: &Observation, action: Action) -> Option<usize> {
    let card = match action {
        Action::Take(tokens) if tokens.iter().any(|&amount| amount > 0) => return Some(0),
        Action::BuyVisible(slot) => observation.market[usize::from(slot)],
        Action::BuyReserved(slot) => {
            observation.players[usize::from(observation.current)].reserved[usize::from(slot)].card
        }
        _ => return None,
    };
    let card = CARDS.get(usize::from(card))?;
    (card.tier == 1 && card.points > 0).then_some(1)
}

pub fn compare_terminal(
    model: &'static transfer::Model,
    observation: &Observation,
    legal: &[Action],
    selected: Action,
    policy_seed: u64,
) -> Result<Value, Box<dyn std::error::Error>> {
    let Some(selected_class) = terminal_action_class(observation, selected) else {
        return Ok(json!({"status": "other-action"}));
    };
    let alternatives: Vec<_> = legal.iter().copied()
        .filter(|&action| terminal_action_class(observation, action) == Some(1 - selected_class))
        .collect();
    if alternatives.is_empty() {
        return Ok(json!({"status": "no-counterpart"}));
    }
    let seed = policy_seed.wrapping_add(614_219 * (u64::from(observation.turns) + 1));
    let mut rank = search_agent(model, seed, 0, SearchPlan::Fixed);
    let alternative = rank.select_action(observation, &alternatives);
    let actions = if selected_class == 0 { [selected, alternative] } else { [alternative, selected] };
    let seat = usize::from(observation.current);
    let mut scores = [[None; 3]; 2];
    for (block_index, block) in scores.iter_mut().enumerate() {
        let mut rng = Rng::new(seed.wrapping_add([429_713, 721_777][block_index]));
        for pair in block {
            let world = observation.determinize(&mut rng).map_err(|error| format!("{error:?}"))?;
            let continuation_seed = rng.next_u64();
            let waited = play_to_outcome(model, world.clone(), actions[0], seat, continuation_seed)?;
            let bought = play_to_outcome(model, world, actions[1], seat, continuation_seed)?;
            *pair = waited.zip(bought).map(|(waited, bought)| [waited, bought]);
        }
    }
    let sums = scores.map(|block| block.into_iter().try_fold(0, |sum, pair| {
        pair.map(|[waited, bought]| sum + i32::from(bought) - i32::from(waited))
    }));
    let preferred_class = if sums.iter().all(|&sum| sum.is_some_and(|value| value >= 2)) {
        Some(1)
    } else if sums.iter().all(|&sum| sum.is_some_and(|value| value <= -2)) {
        Some(0)
    } else {
        None
    };
    let previous = compare_pair(model, observation, actions, seed);
    Ok(json!({
        "status": if preferred_class.is_some() { "confirmed" } else if sums.contains(&None) { "unfinished" } else { "uncertain" },
        "actions": action_targets(actions), "selected_class": selected_class,
        "preferred_class": preferred_class, "half_points": scores, "half_point_margins": sums,
        "search_estimate": previous.map(|(margins, visits)| json!({"margins": margins, "visits": visits})),
    }))
}

fn play_to_outcome(
    model: &'static transfer::Model,
    mut state: GameState,
    first: Action,
    seat: usize,
    seed: u64,
) -> Result<Option<u8>, Box<dyn std::error::Error>> {
    let mut actors: [NeuralAgent; 2] = std::array::from_fn(|index| {
        search_agent(model, seed.wrapping_add(5_311 * index as u64), 0, SearchPlan::Tactical)
    });
    state.apply_action(first).map_err(|error| format!("illegal forced action {first:?}: {error:?}"))?;
    let mut legal = ActionSet::new();
    for _ in 0..320 {
        if let Some(outcome) = state.outcome() {
            return Ok(Some(if outcome.winners & (1 << seat) == 0 {
                0
            } else {
                2 / outcome.winners.count_ones() as u8
            }));
        }
        let current = state.current_player();
        let observation = state.observe(current);
        state.legal_actions(&mut legal);
        let restricted = round_end::restrict(&observation, &legal);
        let actions = match &restricted {
            Some(round_end::Decision::Finish(actions) | round_end::Decision::Block(actions)) => actions,
            None => &legal,
        };
        let action = actors[current].select_action(&observation, actions);
        state.apply_action(action).map_err(|error| format!("illegal continuation {action:?}: {error:?}"))?;
    }
    Ok(None)
}

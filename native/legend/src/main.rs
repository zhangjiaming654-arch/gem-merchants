use serde::Deserialize;
use serde_json::{Value, json};
use splendor_agents::{Agent, SearchConfig, neural_search::NeuralAgent, transfer};
use splendor_core::{Action, ActionSet, GameState, NONE, Observation, Phase, Player, Reservation, Rng};
use std::io::{self, BufRead, Write};
use std::time::Instant;

mod entity_backend;
mod payment;
mod round_end;
mod training_root;

#[derive(Deserialize)]
struct Held {
    card: u8,
    tier: u8,
    public: bool,
}

#[derive(Deserialize)]
struct Seat {
    gems: [u8; 6],
    discounts: [u8; 5],
    score: u8,
    owned: Vec<u8>,
    nobles: Vec<u8>,
    reserved: Vec<Held>,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Move {
    Take { tokens: [u8; 5] },
    BuyMarket { slot: u8 },
    BuyReserved { slot: u8 },
    ReserveMarket { slot: u8 },
    ReserveDeck { tier: u8 },
}

impl From<Move> for Action {
    fn from(action: Move) -> Self {
        match action {
            Move::Take { tokens } => Action::Take(tokens),
            Move::BuyMarket { slot } => Action::BuyVisible(slot),
            Move::BuyReserved { slot } => Action::BuyReserved(slot),
            Move::ReserveMarket { slot } => Action::ReserveVisible(slot),
            Move::ReserveDeck { tier } => Action::ReserveDeck(tier),
        }
    }
}

#[derive(Deserialize)]
struct Request {
    current: u8,
    turns: u32,
    phase: String,
    final_round: bool,
    bank: [u8; 6],
    market: [u8; 12],
    remaining: [u8; 3],
    nobles: Vec<u8>,
    players: [Seat; 2],
    #[serde(default)]
    legal: Vec<Move>,
    training_iterations: Option<u32>,
    #[serde(default)]
    compare_training_actions: bool,
    training_purchase_classes: Option<[Vec<usize>; 2]>,
    #[serde(default)]
    training_terminal: bool,
}

fn noble_bits(ids: &[u8]) -> Result<u16, Box<dyn std::error::Error>> {
    let mut bits = 0;
    for &id in ids {
        if id >= 10 || bits & (1 << id) != 0 {
            return Err("invalid noble set".into());
        }
        bits |= 1 << id;
    }
    Ok(bits)
}

impl Request {
    fn observation(&self) -> Result<Observation, Box<dyn std::error::Error>> {
        let phase = match self.phase.as_str() {
            "action" => Phase::Main,
            "discard" => Phase::Return,
            "noble" => Phase::Noble,
            _ => return Err("unknown decision phase".into()),
        };
        let mut players = [Player::default(); 4];
        let mut counts = [0; 4];
        for (index, seat) in self.players.iter().enumerate() {
            let player = &mut players[index];
            player.tokens = seat.gems;
            player.bonuses = seat.discounts;
            player.score = seat.score;
            player.nobles = noble_bits(&seat.nobles)?;
            for &card in &seat.owned {
                if card >= 90 || player.owned & (1 << card) != 0 {
                    return Err("invalid owned card set".into());
                }
                player.owned |= 1 << card;
            }
            if seat.reserved.len() > player.reserved.len() {
                return Err("too many reservations".into());
            }
            counts[index] = seat.reserved.len() as u8;
            for (index_in_hand, held) in seat.reserved.iter().enumerate() {
                if index != self.current as usize && !held.public && held.card != NONE {
                    return Err("opponent blind reservation must be redacted".into());
                }
                player.reserved[index_in_hand] = Reservation {
                    card: held.card,
                    tier: held.tier,
                    public: held.public,
                };
            }
        }
        Ok(Observation {
            players,
            reserved_counts: counts,
            count: 2,
            viewer: self.current,
            current: self.current,
            bank: self.bank,
            market: self.market,
            remaining: self.remaining,
            nobles: noble_bits(&self.nobles)?,
            phase,
            final_round: self.final_round,
            turns: self.turns,
        })
    }
}

#[derive(Clone, Copy)]
enum SearchPlan {
    Fixed,
    Gumbel,
    Race,
    Tactical,
    TacticalPayment,
    TacticalProbe,
    TacticalWorld8,
    TacticalQ,
    TacticalCertainFinish,
}

impl SearchPlan {
    fn parse(name: &str) -> Result<Self, Box<dyn std::error::Error>> {
        match name {
            "fixed" => Ok(Self::Fixed),
            "gumbel" => Ok(Self::Gumbel),
            "race" => Ok(Self::Race),
            "tactical" => Ok(Self::Tactical),
            "tactical-payment" => Ok(Self::TacticalPayment),
            "tactical-probe" => Ok(Self::TacticalProbe),
            "tactical-world8" => Ok(Self::TacticalWorld8),
            "tactical-q-tiebreak" => Ok(Self::TacticalQ),
            "tactical-certain-finish" => Ok(Self::TacticalCertainFinish),
            _ => Err(format!("unknown search plan {name:?}").into()),
        }
    }

    fn iterations(self, base: u32, observation: &Observation) -> u32 {
        if !matches!(self, Self::Race) || base == 0 {
            return base;
        }
        let score = observation.players[0].score.max(observation.players[1].score);
        if observation.final_round || score >= 12 {
            base.saturating_add(base / 2)
        } else if observation.turns < 22 && score < 6 {
            (base / 2).max(1)
        } else {
            base
        }
    }

    fn guards_endgame(self) -> bool {
        matches!(
            self,
            Self::Tactical
                | Self::TacticalPayment
                | Self::TacticalProbe
                | Self::TacticalWorld8
                | Self::TacticalQ
                | Self::TacticalCertainFinish
        )
    }
}

#[derive(Default)]
struct DecisionStats {
    finishes: u64,
    blocks: u64,
    payment_comparisons: u64,
    changed_payments: u64,
    searched_roots: u64,
    root_edges: u64,
    single_edge_roots: u64,
    challenger_probes: u64,
    root_value_tiebreaks: u64,
    first_guaranteed_finishes: u64,
}

fn value_tiebreak(
    preliminary: Action,
    legal: &[Action],
    targets: &splendor_agents::neural_search::SearchTargets,
) -> Option<Action> {
    let index = splendor_agents::neural::action_index(preliminary)?;
    let visits = targets.visits[index];
    if visits < 2 {
        return None;
    }
    let original = targets.q[index]?;
    legal.iter().copied().filter_map(|action| {
        let slot = splendor_agents::neural::action_index(action)?;
        let value = targets.q[slot]?;
        (targets.visits[slot] == visits && value >= original + 0.03).then_some((action, value))
    }).max_by(|(_, a), (_, b)| a.total_cmp(b)).map(|(action, _)| action)
}

fn decide(
    agent: &mut NeuralAgent,
    request: Request,
    plan: SearchPlan,
    iterations: u32,
    policy_seed: u64,
    stats: &mut DecisionStats,
    payment_evaluator: &mut Option<NeuralAgent>,
) -> Result<Value, Box<dyn std::error::Error>> {
    let observation = request.observation()?;
    let world = observation.determinize(&mut Rng::new(0))?;
    let mut actual = ActionSet::new();
    world.legal_actions(&mut actual);
    if actual.is_empty() {
        return Err("canonical position has no legal action".into());
    }
    let supplied: Vec<Action> = request.legal.into_iter().map(Action::from).collect();
    if observation.phase == Phase::Main
        && (supplied.len() != actual.len() || actual.iter().any(|a| !supplied.contains(a)))
    {
        return Err(format!("native legal actions differ: supplied {supplied:?}, canonical {actual:?}").into());
    }
    let budget = match request.training_iterations {
        Some(training) if (1..=256).contains(&training) && observation.phase == Phase::Main => training,
        Some(_) => return Err("invalid training search request".into()),
        None => plan.iterations(iterations, &observation),
    };
    agent.set_search_iterations(budget);
    let first_guarantee = if matches!(plan, SearchPlan::TacticalCertainFinish) {
        round_end::certain_first_finish(&observation, &actual)
    } else {
        None
    };
    let restricted = if let Some(actions) = first_guarantee {
        stats.first_guaranteed_finishes += 1;
        Some(round_end::Decision::Finish(actions))
    } else if plan.guards_endgame() {
        round_end::restrict(&observation, &actual)
    } else {
        None
    };
    let legal = match &restricted {
        Some(round_end::Decision::Finish(actions)) => {
            stats.finishes += 1;
            actions
        }
        Some(round_end::Decision::Block(actions)) => {
            stats.blocks += 1;
            actions
        }
        None => &actual,
    };
    let mut selected = agent.select_action(&observation, legal);
    if let Some(targets) = &agent.search_targets {
        if matches!(plan, SearchPlan::TacticalQ) && request.training_iterations.is_none() {
            if let Some(action) = value_tiebreak(selected, legal, targets) {
                selected = action;
                stats.root_value_tiebreaks += 1;
            }
        }
        let edges = targets.visits.iter().filter(|&&visits| visits > 0).count() as u64;
        stats.searched_roots += 1;
        stats.root_edges += edges;
        stats.single_edge_roots += u64::from(edges == 1);
        stats.challenger_probes += u64::from(agent.root_challenger_probed);
    }
    let mut response = match selected {
        Action::Return(tokens) => json!({"return":tokens}),
        Action::Noble(id) => json!({"noble":id}),
        _ => {
            let index = supplied.iter().position(|a| *a == selected).ok_or("worker returned an unsupported action")?;
            let targets = agent.policy_target().map(|target| {
                supplied.iter().map(|action| {
                    splendor_agents::neural::action_index(*action)
                        .map(|slot| target[slot])
                        .unwrap_or(0.0)
                }).collect::<Vec<f32>>()
            });
            json!({"index":index,"targets":targets})
        }
    };
    let (simulations, evaluations) = agent.work_counts();
    response["work"] = json!({"simulations": simulations, "evaluations": evaluations});
    if plan.guards_endgame() {
        response["work"]["finish_guards"] = json!(stats.finishes);
        response["work"]["block_guards"] = json!(stats.blocks);
        response["work"]["searched_roots"] = json!(stats.searched_roots);
        response["work"]["allocated_roots"] = json!(agent.buckets.iter().sum::<u64>());
        response["work"]["skipped_roots"] = json!(agent.buckets[0]);
        response["work"]["early_stops"] = json!(agent.buckets[..5].iter().sum::<u64>());
        response["work"]["extra_roots"] = json!(agent.buckets[6..10].iter().sum::<u64>());
        response["work"]["root_edges"] = json!(stats.root_edges);
        response["work"]["single_edge_roots"] = json!(stats.single_edge_roots);
        response["work"]["challenger_probes"] = json!(stats.challenger_probes);
        response["work"]["root_value_tiebreaks"] = json!(stats.root_value_tiebreaks);
        response["work"]["first_guaranteed_finishes"] = json!(stats.first_guaranteed_finishes);
    }
    if let Some(evaluator) = payment_evaluator {
        if let Some(decision) = payment::choose(evaluator, &observation, selected, policy_seed)? {
            stats.payment_comparisons += 1;
            if let Some(tokens) = decision.changed {
                response["payment"] = json!(tokens);
                stats.changed_payments += 1;
            }
        }
        let (_, payment_evaluations) = evaluator.work_counts();
        response["work"]["payment_evaluations"] = json!(payment_evaluations);
        response["work"]["payment_comparisons"] = json!(stats.payment_comparisons);
        response["work"]["changed_payments"] = json!(stats.changed_payments);
        response["work"]["evaluations"] = json!(evaluations + payment_evaluations);
    }
    if request.training_iterations.is_some() && observation.turns < 124 {
        if let Some(mut training) = training_root::capture(agent, &observation, &supplied) {
            if request.compare_training_actions {
                training["comparison"] = training_root::compare(
                    agent.external_model.expect("training model loaded"),
                    &observation,
                    &supplied,
                    selected,
                    policy_seed,
                );
            }
            if let Some(classes) = &request.training_purchase_classes {
                training["comparison"] = training_root::compare_purchase_classes(
                    agent.external_model.expect("training model loaded"), &observation,
                    &supplied, legal, selected, classes, policy_seed,
                )?;
            }
            if request.training_terminal {
                training["terminal_comparison"] = training_root::compare_terminal(
                    agent.external_model.expect("training model loaded"),
                    &observation, legal, selected, policy_seed,
                )?;
            }
            response["training"] = training;
        }
    }
    Ok(response)
}

#[cfg(test)]
mod value_tiebreak_tests {
    use super::*;

    #[test]
    fn only_changes_a_legal_equally_visited_move_with_a_clear_value_margin() {
        let first = Action::BuyVisible(0);
        let higher = Action::BuyVisible(1);
        let weaker_evidence = Action::BuyVisible(2);
        let mut visits = [0; splendor_agents::neural::ACTIONS];
        let mut q = [None; splendor_agents::neural::ACTIONS];
        for (action, count, value) in [(first, 3, 0.5), (higher, 3, 0.54), (weaker_evidence, 2, 0.9)] {
            let slot = splendor_agents::neural::action_index(action).unwrap();
            visits[slot] = count;
            q[slot] = Some(value);
        }
        let mut targets = splendor_agents::neural_search::SearchTargets {
            visits, q, root_value: 0.6, network_value: 0.5,
        };
        assert_eq!(value_tiebreak(first, &[first, higher, weaker_evidence], &targets), Some(higher));
        assert_eq!(value_tiebreak(first, &[first, weaker_evidence], &targets), None);
        targets.q[splendor_agents::neural::action_index(higher).unwrap()] = Some(0.52);
        assert_eq!(value_tiebreak(first, &[first, higher], &targets), None);
    }
}

fn verify_backend(model_path: &str, accelerated: &transfer::Model) -> Result<(), Box<dyn std::error::Error>> {
    let reference = transfer::Model::from_bytes(&std::fs::read(model_path)?);
    let mut rng = Rng::new(6152);
    let mut positions = Vec::new();
    for seed in 0..8 {
        let mut game = GameState::new(2, seed)?;
        let mut legal = ActionSet::new();
        for turn in 0..48 {
            game.legal_actions(&mut legal);
            if legal.is_empty() || game.is_terminal() {
                break;
            }
            if turn % 8 == 0 {
                let observation = game.observe(game.current_player());
                positions.push((transfer::encode(&observation, &mut rng), transfer::public_context(&observation)));
            }
            game.apply_action(legal[rng.index(legal.len())])?;
        }
    }
    let (features, context) = &positions[0];
    accelerated.infer_with_context(features, context);
    let start = Instant::now();
    let expected: Vec<_> = positions.iter().map(|(x, c)| reference.infer_with_context(x, c)).collect();
    let reference_ms = start.elapsed().as_secs_f64() * 1000.0;
    let start = Instant::now();
    let actual: Vec<_> = positions.iter().map(|(x, c)| accelerated.infer_with_context(x, c)).collect();
    let accelerated_ms = start.elapsed().as_secs_f64() * 1000.0;
    let mut policy_error = 0.0f32;
    let mut value_error = 0.0f32;
    for ((p_a, v_a), (p_b, v_b)) in expected.iter().zip(&actual) {
        for (&a, &b) in p_a.iter().zip(p_b) {
            if !a.is_finite() || !b.is_finite() {
                return Err("non-finite policy logit".into());
            }
            policy_error = policy_error.max((a - b).abs());
        }
        for (&a, &b) in v_a.iter().zip(v_b) {
            if !a.is_finite() || !b.is_finite() {
                return Err("non-finite value estimate".into());
            }
            value_error = value_error.max((a - b).abs());
        }
    }
    println!("{} positions, max errors policy {policy_error:.8} and value {value_error:.8}, \
        native {reference_ms:.1} ms, accelerated {accelerated_ms:.1} ms", positions.len());
    if policy_error > 0.0001 || value_error > 0.0001 {
        return Err("tensor inference exceeded reference tolerance".into());
    }
    Ok(())
}

fn search_agent(
    model: &'static transfer::Model,
    seed: u64,
    iterations: u32,
    plan: SearchPlan,
) -> NeuralAgent {
    let mut agent = NeuralAgent::new(seed, SearchConfig { iterations, depth: 24, ..Default::default() });
    agent.transferred = true;
    agent.external_model = Some(model);
    agent.cpuct = 0.4;
    agent.fpu_reduction = 0.02965;
    agent.uniform_prior = 0.0;
    agent.gate_profile = if iterations==0 {0} else {41};
    agent.world_pool = if matches!(plan, SearchPlan::TacticalWorld8) { 8 } else { 3 };
    if matches!(plan, SearchPlan::TacticalProbe) {
        agent.root_challenger_ratio = Some(0.55);
    }
    agent.gumbel = matches!(plan, SearchPlan::Gumbel) && iterations > 0;
    agent.gumbel_max_considered = 4;
    agent.capture_search_targets = true;
    agent
}

fn payment_agent(
    model: &'static transfer::Model,
    seed: u64,
    plan: SearchPlan,
) -> Option<NeuralAgent> {
    matches!(plan, SearchPlan::TacticalPayment)
        .then(|| search_agent(model, seed ^ 0xa596_48c1, 0, SearchPlan::Fixed))
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut arguments = std::env::args().skip(1);
    let model_file = arguments.next().ok_or("model path required")?;
    let iterations: u32 = arguments.next().ok_or("iteration count required")?.parse()?;
    let mut seed: u64 = arguments.next().ok_or("policy seed required")?.parse()?;
    let plan = SearchPlan::parse(&arguments.next().unwrap_or_else(|| "fixed".to_owned()))?;
    let model = if let Some(python) = arguments.next() {
        let script = arguments.next().ok_or("Entity backend path required")?;
        entity_backend::start(&python, &script, &model_file)?;
        transfer::Model::with_entity_backend(entity_backend::infer)
    } else {
        transfer::Model::from_bytes(&std::fs::read(&model_file)?)
    };
    if let Some(command) = arguments.next() {
        if command != "verify" || arguments.next().is_some() {
            return Err("expected optional verify command".into());
        }
        return verify_backend(&model_file, &model);
    }
    let model = Box::leak(Box::new(model));
    let mut agent = search_agent(model, seed, iterations, plan);
    let mut stats = DecisionStats::default();
    let mut payment_evaluator = payment_agent(model, seed, plan);
    let mut stdout = io::stdout().lock();
    for line in io::stdin().lock().lines() {
        let line = line?;
        if line == "shutdown" {
            writeln!(stdout, "{}", json!({"stopped": true}))?;
            stdout.flush()?;
            break;
        }
        if let Some(new_seed) = line.strip_prefix("reset ") {
            seed = new_seed.parse()?;
            agent = search_agent(model, seed, iterations, plan);
            stats = DecisionStats::default();
            payment_evaluator = payment_agent(model, seed, plan);
            writeln!(stdout, "{}", json!({"reset": true}))?;
            stdout.flush()?;
            continue;
        }
        let request = serde_json::from_str(&line)?;
        let response = match decide(&mut agent, request, plan, iterations, seed, &mut stats, &mut payment_evaluator) {
            Ok(value) => value,
            Err(error) => json!({"error":error.to_string()}),
        };
        writeln!(stdout, "{response}")?;
        stdout.flush()?;
    }
    Ok(())
}

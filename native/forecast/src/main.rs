#![allow(dead_code)]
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
    viewer:u8,
    #[serde(default)] rating:f32,
    compare:Option<[Move;2]>,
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
                if index != self.viewer as usize && !held.public && held.card != NONE {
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
            viewer: self.viewer,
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

// The observation comes from the human's seat, even while the rival is moving.
// Unknown reservations are sampled from that observation, never supplied by the UI.
// Human perspective only. Compare two moves with matched hypothetical draws before either is taken.
fn exact(v:f64)->[f32;3]{if v>0.75{[1.,0.,0.]}else if v<0.25{[0.,0.,1.]}else{[0.,1.,0.]}}
fn quick_eval(q:&mut NeuralAgent,actor:&Observation,moves:&[Action],skill:f32)->[f32;3]{
    if let Some(z)=splendor_agents::proof::resolved(actor,moves){return exact(z)}
    let val=q.odds_value(actor) as f32;
    splendor_agents::tide::odds(actor,skill,[val,val,0.,val,0.,0.])
}
fn next_probability(st:&GameState,candidate:Action,viewer:usize,skill:f32,quick:&mut NeuralAgent)
    ->Result<f32,Box<dyn std::error::Error>>{
    let mut state=st.clone();
    state.apply_action(candidate).map_err(|_|"candidate rejected")?;
    for _ in 0..6{
        if let Some(w)=state.outcome(){return Ok(if w.winners==1<<viewer {1.}else{0.})}
        let actor=state.observe(state.current_player());
        let mut moves=ActionSet::new();
        state.legal_actions(&mut moves);
        if actor.phase==Phase::Main{
            if moves.is_empty(){state.pass_if_no_main_action().map_err(|_|"pass rejected")?;continue}
            let own=actor.current as usize==viewer;
            let probs=quick_eval(quick,&actor,&moves,if own{skill}else{-skill});
            return Ok(probs[if own{0}else{2}]);
        }
        let pick=splendor_agents::StrongHeuristicAgent.select_action(&actor,&moves);
        state.apply_action(pick).map_err(|_|"extra action rejected")?;
    }
    Err("unresolved secondary decisions".into())
}

// Win / draw / loss from the human seat. Keep the base network for nonterminal
// continuations, but measure immediate outcomes from all legal hidden sets.
fn terminal_readout(loss:f64,draw:f64,choice:Option<usize>,sims:u32)->Value{
    let probs=[(1.-loss-draw).max(0.),draw,loss];
    let fixed=probs.iter().any(|&p|p>=1.-1e-12);
    json!({"raw":if fixed && draw>0.999999{0.5}else{probs[0]},"probs":probs,
        "exact":fixed,"choice":choice,"simulations":sims,"reply_loss":loss,"reply_draw":draw,"last_reply":true})
}
fn after_choice(o:&Observation,a:Action,idx:Option<usize>,mut p:[f32;3],sims:u32,legal:&[Action])->Value{
    if o.current==0 && o.viewer==0 && (o.players[0].score>=7 || o.players[1].score>=7) {
        let risk=splendor_agents::proof::next_risk(o,a);
        if risk.loss>0. || risk.final_reply{
            // An irrevocable result is exact only when no other legal move could improve it.
            // Otherwise, show a conditional estimate for the selected line.
            let mut z=if risk.final_reply || risk.loss>=1. {
                terminal_readout(risk.loss,risk.draw,idx,sims)
            }else{
                let cap=(1.-risk.loss) as f32;
                if p[0]+p[1]>cap{
                    let ratio=cap/(p[0]+p[1]);
                    p[0]*=ratio;p[1]*=ratio;p[2]=risk.loss as f32;
                }
                json!({"raw":p[0],"probs":p,"simulations":sims,"choice":idx,"reply_loss":risk.loss})
            };
            if z["exact"]==true && risk.loss+risk.draw>0. && legal.iter().any(|&b|{
                let alt=splendor_agents::proof::next_risk(o,b);
                alt.loss+alt.draw<1. || (risk.loss>=1. && alt.loss<1.)
            }){
                z["exact"]=json!(false);
                z["raw"]=z["probs"][0].clone();
            }
            z["for_choice"]=json!(true);
            return z
        }
    }
    json!({"raw":p[0],"probs":p,"simulations":sims,"choice":idx})
}

fn evaluate(model:&'static transfer::Model,request:Request,_iterations:u32,plan:SearchPlan,seed:u64,agent:&mut NeuralAgent)->Result<Value,Box<dyn std::error::Error>>{
    let o=request.observation()?;
    if o.phase!=Phase::Main || o.current>1 || o.viewer>1 || o.turns>=123 {
        return Err("not a supported decision".into());
    }
    let human=o.current==o.viewer;
    let skill=request.rating.clamp(-1.,1.);
    let mut rng=Rng::new(seed^u64::from(o.turns).wrapping_mul(0x9e3779b97f4a7c15));
    let mut st=o.determinize(&mut rng)?;
    let mut moves=ActionSet::new();
    st.legal_actions(&mut moves);
    let mut actor=st.observe(o.current as usize);
    if let Some(actions)=request.compare{
        let [x,y]=actions.map(Action::from);
        if !human || !moves.contains(&x) || !moves.contains(&y){return Err("invalid comparison".into());}
        let mut actual=0.;let mut alternate=0.;let mut sum2=0.;
        let n=12;
        for _ in 0..n{
            let common=o.determinize(&mut rng)?;
            let init=rng.next_u64();
            let mut a=search_agent(model,init,0,plan);
            let mut b=search_agent(model,init,0,plan);
            let p=next_probability(&common,x,o.viewer as usize,skill,&mut a)?;
            let q=next_probability(&common,y,o.viewer as usize,skill,&mut b)?;
            actual+=p;
            alternate+=q;
            sum2+=(q-p)*(q-p);
        }
        let count=n as f32;
        let se=((sum2/count-((actual-alternate)/count).powi(2)).max(0.)/(count-1.)).sqrt();
        return Ok(json!({"played":actual/count,"proposed":alternate/count,"samples":n,"se":se}));
    }
    let supplied:Vec<Action>=request.legal.into_iter().map(Action::from).collect();
    let index=|a:Action| supplied.iter().position(|x|*x==a);
    if human && !moves.is_empty(){
        let restricted=round_end::certain_first_finish(&actor,&moves).or_else(||
            round_end::restrict(&actor,&moves).map(|kind|match kind{
                round_end::Decision::Finish(s)|round_end::Decision::Block(s)=>s
            }));
        let legal=restricted.as_deref().unwrap_or(&moves);
        if let Some(x)=splendor_agents::proof::resolved(&actor,&moves){
            return Ok(json!({"exact":true,"raw":x,"probs":exact(x),"simulations":0,"choice":index(legal[0])}));
        }
        let chosen=agent.select_action(&actor,legal);
        if let Some(x)=agent.search_targets.as_ref(){
            let n=x.visits.iter().sum::<u32>();
            let i=splendor_agents::neural::action_index(chosen).ok_or("no index")?;
            let count=x.visits.iter().filter(|&&a|a>0).count() as f32;
            let prob=splendor_agents::tide::odds(&actor,skill,[x.network_value,x.root_value,n as f32,
                x.q[i].unwrap_or(x.root_value),x.visits[i] as f32/n as f32,count]);
            return Ok(after_choice(&o,chosen,index(chosen),prob,n,&moves));
        }
        if let Some(v)=agent.prior_value{
            let prob=splendor_agents::tide::odds(&actor,skill,[v as f32,v as f32,0.,v as f32,0.,0.]);
            return Ok(after_choice(&o,chosen,index(chosen),prob,0,&moves));
        }
        if o.current==0 && (o.players[0].score>=7 || o.players[1].score>=7) {
            let mut q=search_agent(model,rng.next_u64(),0,plan);
            let prob=quick_eval(&mut q,&actor,&moves,skill);
            return Ok(after_choice(&o,chosen,index(chosen),prob,0,&moves))
        }
    }
    if !human && o.viewer==0 && o.current==1 && (o.players[1].score>=7 || o.final_round){
        let risk=splendor_agents::proof::last_risk(&o);
        if risk.final_reply || risk.loss>=1.{
            return Ok(terminal_readout(risk.loss,risk.draw,None,0))
        }
        if risk.loss>0.{
            // Do not count immediate losses twice. Draw samples only for the unresolved branch.
            let mut quick=search_agent(model,rng.next_u64(),0,plan);
            let mut acc=[0f64;3];
            let mut accepted=0;
            for i in 0..128{
                if i>0{
                    st=o.determinize(&mut rng)?;
                    actor=st.observe(1);
                    st.legal_actions(&mut moves);
                }
                if splendor_agents::proof::resolved(&actor,&moves)==Some(1.){continue}
                let v=quick_eval(&mut quick,&actor,&moves,-skill);
                for k in 0..3{acc[k]+=v[2-k] as f64;}
                accepted+=1;
                if accepted==6{break}
            }
            if accepted==0{
                // At most 1/128 of the weight on average. No extra model searches.
                acc=[0.5,0.,0.5];accepted=1;
            }
            for v in &mut acc{*v*=(1.-risk.loss)/accepted as f64;}
            acc[2]+=risk.loss;
            return Ok(json!({"raw":acc[0],"probs":acc,"simulations":0,"reply_loss":risk.loss,"survivors":accepted}))
        }
    }

    let hidden=o.players.iter().enumerate().any(|(i,p)|p.reserved[..o.reserved_counts[i] as usize].iter().any(|h|!h.public));
    let repeats=if hidden{6}else{1};
    let mut quick=search_agent(model,rng.next_u64(),0,plan);
    let mut prob=[0f32;3];
    for i in 0..repeats{
        if i>0{
            st=o.determinize(&mut rng)?;
            actor=st.observe(o.current as usize);
            st.legal_actions(&mut moves);
        }
        let mut v=quick_eval(&mut quick,&actor,&moves,if human{skill}else{-skill});
        if !human{v.reverse()}
        for k in 0..3{prob[k]+=v[k]/repeats as f32;}
    }
    Ok(json!({"raw":prob[0],"probs":prob,"simulations":0}))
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
    agent.gate_profile=match iterations {96=>2,120=>41,_=>0};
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
            writeln!(stdout, "{}", json!({"reset": true}))?;
            stdout.flush()?;
            continue;
        }
        let request = serde_json::from_str(&line)?;
        let response = match evaluate(model,request,iterations,plan,seed,&mut agent) {
            Ok(value) => value,
            Err(error) => json!({"error":error.to_string()}),
        };
        writeln!(stdout, "{response}")?;
        stdout.flush()?;
    }
    Ok(())
}

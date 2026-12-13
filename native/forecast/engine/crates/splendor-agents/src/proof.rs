#![allow(dead_code)]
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


// A proof is based only on the acting side's observation. A hidden reply is never read from the actual deck.
pub fn resolved(o:&Observation,legal:&[Action])->Option<f64>{
    if o.phase!=Phase::Main || o.count!=2 || o.current!=o.viewer{return None;}
    if o.current==0{
        if o.players[0].score+8<15{return None;}
        return certain_first_finish(o,legal).map(|_|1.);
    }
    if !o.final_round && o.players[1].score+8<15{return None;}
    let other=rank(o.players[0],0);
    let mut value=0.0_f64;
    for &a in legal{
        let (player,_)=project(o,o.players[1],a);
        let extra=noble_points(o.nobles,&player);
        if !o.final_round && player.score+extra<15 {continue;}
        match rank(player,extra).cmp(&other){
            Ordering::Greater=>return Some(1.),
            Ordering::Equal=>value=0.5,
            _=>()
        }
    }
    if o.final_round{Some(value)}else{None}
}

// Two-ply certificate for the second player, based entirely on that player's information set.
// Require a currently known, affordable closing card after *every* legal opponent reply.
fn ends_after(o:&Observation,men:&Player,rival:&Player,removed:Option<usize>,nobles:u16,claimed:Option<u8>)->bool{
    let mut mine=[(NONE,usize::MAX);16];
    let mut n=0;
    let mut add=|id:u8,s:usize|{
        if id!=NONE && affordable(men,id) && men.score+CARDS[id as usize].points+3>=WIN_SCORE{
            mine[n]=(id,s);n+=1;
        }
    };
    for (i,c) in o.market.iter().enumerate(){
        if Some(i)!=removed{add(*c,i);}
    }
    for r in men.reserved{add(r.card,usize::MAX);}
    if let Some(c)=claimed{add(c,usize::MAX);}
    if n==0{return false}
    let beats=|mask:u16,foe:Player,loss:Option<usize>|mine[..n].iter().any(|&(id,slot)|{
        if Some(slot)==loss{return false}
        let last=purchase(*men,id);
        let inc=noble_points(mask,&last);
        last.score+inc>=WIN_SCORE && rank(last,inc)>rank(foe,0)
    });
    let holds=|mut foe:Player,lost:Option<usize>|{
        let eligible=eligible_nobles(nobles,&foe.bonuses);
        if eligible==0{return beats(nobles,foe,lost)}
        foe.score+=NOBLE_POINTS;
        (0..10).all(|i|eligible&(1<<i)==0 || beats(nobles^(1<<i),foe,lost))
    };
    if !holds(*rival,None){return false}
    for (i,&id) in o.market.iter().enumerate(){
        if Some(i)==removed || id==NONE{continue}
        if o.reserved_counts[0]<3 && !holds(*rival,Some(i)){return false}
        if affordable(rival,id) && !holds(purchase(*rival,id),Some(i)){return false}
    }
    let known=o.players[0].owned|o.players[1].owned|card_mask(o.market)
        |card_mask(o.players.iter().flat_map(|p|p.reserved.iter().map(|r|r.card)));
    let holds0=&rival.reserved[..o.reserved_counts[0]as usize];
    let mut potential=card_mask(holds0.iter().map(|r|r.card));
    let mut tiers=holds0.iter().filter(|r|r.card==NONE).fold(0u8,|bits,r|bits|(1<<r.tier));
    if let Some(k)=removed && o.remaining[k/4]!=0{tiers|=1<<(k/4);}
    if tiers>0{
        for (j,c) in CARDS.iter().enumerate(){
            if known&(1u128<<j)==0 && tiers&(1<<c.tier)!=0{potential|=1u128<<j;}
        }
    }
    while potential!=0{
        let id=potential.trailing_zeros() as u8;
        potential &= potential-1;
        if affordable(rival,id) && !holds(purchase(*rival,id),None){return false}
    }
    true
}
pub fn two_turn(o:&Observation,choice:Action)->bool{
    if o.count!=2 || o.current!=1 || o.viewer!=1 || o.phase!=Phase::Main || o.final_round{return false}
    let actor=o.players[1];
    let (mut me,lost)=project(o,actor,choice);
    let mut claimed=None;
    if me.score+3+MAX_CARD_POINTS+NOBLE_POINTS<15{return false}
    match choice{
        Action::Take(t)=>{for i in 0..5{me.tokens[i]+=t[i];}},
        Action::ReserveVisible(k)=>{
            if o.bank[5]>0{me.tokens[5]+=1;}
            claimed=Some(o.market[k as usize]);
        },
        Action::BuyReserved(_)|Action::BuyVisible(_)=>{
            let id=match choice{
                Action::BuyVisible(i)=>o.market[i as usize],
                Action::BuyReserved(i)=>{me.reserved[i as usize].card=NONE;actor.reserved[i as usize].card},
                _=>unreachable!()
            };
            // Lower bounds valid for *every* payment, including substitution with gold.
            let mut bill=0u8;
            for k in 0..5{
                let need=CARDS[id as usize].cost[k].saturating_sub(actor.bonuses[k]);
                me.tokens[k]=me.tokens[k].saturating_sub(need);
                bill+=need;
            }
            me.tokens[5]=me.tokens[5].saturating_sub(bill);
        },
        _=>return false
    }
    if me.tokens.iter().sum::<u8>()>10{return false}
    let el=eligible_nobles(o.nobles,&me.bonuses);
    me.score+=3*u8::from(el!=0);
    if me.score>=15 || me.score+MAX_CARD_POINTS+NOBLE_POINTS<15{return false}
    let verify=|mask|ends_after(o,&me,&o.players[0],lost,mask,claimed);
    if el==0{verify(o.nobles)}else{(0..10).all(|i|el&(1<<i)==0 || verify(o.nobles^(1<<i)))}
}
pub fn forced_choice(o:&Observation,legal:&[Action],chosen:Action)->Option<ActionSet>{
    if o.current!=1 || o.viewer!=1 || o.final_round || o.players[1].score<4 ||
        legal.len()<2 || resolved(o,legal).is_some() || two_turn(o,chosen){return None}
    let mut wins=ActionSet::new();
    for &a in legal {if a!=chosen && two_turn(o,a){wins.push(a);}}
    (!wins.is_empty()).then_some(wins)
}

// From the starting player's PUBLIC view. Count unknown sets, not ordered draws.
// The second player needs only one winning purchase. If the first player ended,
// a drawing purchase matters only in sets with no winning purchase.
#[derive(Clone, Copy,Debug,Default)]
pub struct LastRisk {
    pub loss:f64, pub draw:f64, pub final_reply:bool,
    pub held:u8, pub tier3:u8, pub target_kinds:u8,
}
fn no_hit(total:usize,bad:usize,take:usize)->f64{
    if take>total-bad{return 0.}
    (0..take).fold(1.,|v,i|v*(total-bad-i)as f64/(total-i)as f64)
}
fn after_first(o:&Observation,first:Player,removed:Option<usize>,mask:u16)->LastRisk{
    let final_reply=first.score>=WIN_SCORE||o.final_round;
    let mut r=LastRisk{final_reply,..Default::default()};
    let foe=o.players[1];
    if !final_reply && foe.score+MAX_CARD_POINTS+NOBLE_POINTS<WIN_SCORE{return r}
    let mut k=[0usize;3];
    let mut total=[0usize;3];
    let mut bad=[0usize;3];
    let mut equal=[0usize;3];
    let hands=&foe.reserved[..o.reserved_counts[1] as usize];
    for h in hands{if h.card==NONE{k[h.tier as usize]+=1;r.held+=1;}}
    r.tier3=k[2] as u8;
    if let Some(i)=removed && o.remaining[i/4]>0{k[i/4]+=1;}
    let classify=|p:Player|{
        let extra=noble_points(mask,&p);
        if !final_reply && p.score+extra<WIN_SCORE{return Ordering::Less}
        rank(p,extra).cmp(&rank(first,0))
    };
    let mut baseline=classify(foe);
    for id in o.market.iter().enumerate().filter(|(i,_)|Some(*i)!=removed).map(|(_,c)|*c)
            .chain(hands.iter().map(|h|h.card)){
        if id!=NONE && affordable(&foe,id){baseline=baseline.max(classify(purchase(foe,id)));}
    }
    if baseline==Ordering::Greater{r.loss=1.;return r}
    if k.iter().any(|&n|n>0){
        let known=first.owned|foe.owned|card_mask(o.market)|
            card_mask(o.players[..2].iter().flat_map(|p|p.reserved.iter().map(|h|h.card)));
        for (j,card) in CARDS.iter().enumerate(){
            let t=card.tier as usize;
            if k[t]==0 || (known>>j)&1!=0{continue}
            total[t]+=1;
            if affordable(&foe,j as u8){
                match classify(purchase(foe,j as u8)){
                    Ordering::Greater=>{bad[t]+=1;r.target_kinds+=1;},
                    Ordering::Equal=>equal[t]+=1,
                    _=>()
                }
            }
        }
    }
    let mut survive=1.;
    let mut strict=if baseline==Ordering::Equal{0.}else{1.};
    for i in 0..3{
        survive*=no_hit(total[i],bad[i],k[i]);
        strict*=no_hit(total[i],bad[i]+equal[i],k[i]);
    }
    r.loss=1.-survive;
    r.draw=if final_reply{(survive-strict).max(0.)}else{0.};
    r
}
pub fn last_risk(o:&Observation)->LastRisk{
    debug_assert!(o.viewer==0 && o.current==1 && o.count==2);
    after_first(o,o.players[0],None,o.nobles)
}
pub fn next_risk(o:&Observation,a:Action)->LastRisk{
    debug_assert!(o.viewer==0 && o.current==0 && o.count==2);
    let (mut me,removed)=project(o,o.players[0],a);
    let claims=eligible_nobles(o.nobles,&me.bonuses);
    if claims==0{return after_first(o,me,removed,o.nobles)}
    me.score+=NOBLE_POINTS;
    (0..10).filter(|i|claims&(1<<i)!=0).map(|i|after_first(o,me,removed,o.nobles^(1<<i)))
        .min_by(|a,b|(a.loss+a.draw).total_cmp(&(b.loss+b.draw))).unwrap()
}

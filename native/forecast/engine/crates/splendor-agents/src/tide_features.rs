// Compact, public evaluation factors in the current player's frame. No order of future draws.
use splendor_core::{Observation,NONE,data::{CARDS,NOBLES,eligible_nobles}};
pub fn factors(o:&Observation)->[f32;46]{
    let mut f=[0f32;46];
    f[0]=o.turns as f32/60.;
    f[1]=o.current as f32;
    for side in 0..2{
        let i=o.current as usize ^ side;
        let p=o.players[i];
        let mut a=[0f32;22];
        a[0]=p.score as f32/15.;
        a[1]=p.owned.count_ones() as f32/12.;
        a[2]=p.tokens.iter().sum::<u8>() as f32/10.;
        a[3]=p.tokens[5] as f32/3.;
        a[4]=o.reserved_counts[i] as f32/3.;
        let mut noble_gap=10u8;
        for (j,noble) in NOBLES.iter().enumerate(){
            if o.nobles&(1<<j)==0 {continue}
            let gap=(0..5).map(|j|noble[j].saturating_sub(p.bonuses[j])).sum::<u8>();
            noble_gap=noble_gap.min(gap);
        }
        a[5]=1./(1.+noble_gap as f32);
        let mut ready=[0f32;3];
        for (j,id) in o.market.iter().copied().chain(p.reserved.iter().map(|h|h.card)).enumerate(){
            if id==NONE{continue}
            let c=CARDS[id as usize];
            let mut b=p.bonuses;
            b[c.bonus as usize]+=1;
            let pts=c.points+3*u8::from(eligible_nobles(o.nobles,&b)!=0);
            let mut gap=0;
            let mut double=0;
            let mut unavailable=0;
            let mut total=0;
            let mut bill=0;
            for k in 0..5{
                let cost=c.cost[k].saturating_sub(p.bonuses[k]);
                let need=cost.saturating_sub(p.tokens[k]);
                total+=need;
                bill+=cost;
                gap=gap.max(need);
                double+=u8::from(need>=2);
                unavailable+=need.saturating_sub(o.bank[k]);
            }
            let missing=total.saturating_sub(p.tokens[5]);
            let reward=pts as f32/5.;
            let u=reward/(1.+missing as f32*0.6+unavailable.saturating_sub(p.tokens[5]) as f32);
            let group=if j>=12{7}else{6};
            a[group]=a[group].max(u);
            if missing==0{
                a[8]+=0.2;
                a[9]=a[9].max((pts as f32+0.5)/(1.+bill as f32));
                a[10]=a[10].max(reward);
                if j>=12{a[11]=a[11].max(reward)}
                if p.score+pts>=15{a[12]=1.;}
            }
            if missing<=1{a[13]=a[13].max(reward)}
            if missing<=2{a[14]=a[14].max(reward)}
            if missing<=3 && gap<=1+p.tokens[5] && double<=1+p.tokens[5] && unavailable<=p.tokens[5] {
                a[15]=a[15].max(reward);
                if p.score+pts>=15{a[16]=1.;}
            }
            if j>=12{a[17]+=u;}
            a[18]+=u*0.2;
            if u>ready[2]{ready[2]=u;ready.sort_unstable_by(|a,b|b.total_cmp(a));}
        }
        a[19..22].copy_from_slice(&ready);
        f[2+side*22..24+side*22].copy_from_slice(&a);
    }
    f
}

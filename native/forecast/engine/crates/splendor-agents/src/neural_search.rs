//! Observation-keyed information-set PUCT. New determinization for each simulation.
use super::{
    Agent, SearchConfig, best,
    neural::{ACTIONS, INPUTS, action_index, features},
    safe_choices,
};
use splendor_core::{Action, Observation, Phase, Rng};
use std::{
    collections::{HashMap, HashSet, VecDeque},
    sync::OnceLock,
};
struct Layer {
    input: usize,
    output: usize,
    weights: Vec<f32>,
    bias: Vec<f32>,
}
impl Layer {
    fn read(input: usize, output: usize, values: &mut impl Iterator<Item = f32>) -> Self {
        Self {
            input,
            output,
            weights: values.take(input * output).collect(),
            bias: values.take(output).collect(),
        }
    }
    fn apply(&self, x: &[f32], out: &mut [f32]) {
        for (row, y) in out.iter_mut().enumerate().take(self.output) {
            let weights = &self.weights[row * self.input..(row + 1) * self.input];
            let (wc, wr) = weights.as_chunks::<8>();
            let (xc, xr) = x.as_chunks::<8>();
            let mut sums = [0f32; 8];
            for (w, x) in wc.iter().zip(xc) {
                for j in 0..8 {
                    sums[j] += w[j] * x[j];
                }
            }
            *y = self.bias[row]
                + sums.iter().sum::<f32>()
                + wr.iter().zip(xr).map(|(w, x)| w * x).sum::<f32>();
        }
    }
}
pub struct Model {
    stem: Layer,
    first: Layer,
    second: Layer,
    policy: Layer,
    value: Layer,
}
impl Model {
    pub fn from_bytes(bytes: &[u8]) -> Self {
        let inputs = match bytes.len() {
            316176 => INPUTS,
            332560 => 322,
            _ => panic!("model byte length"),
        };
        let mut values = bytes
            .as_chunks::<4>()
            .0
            .iter()
            .map(|&c| f32::from_le_bytes(c));
        let model = Self {
            stem: Layer::read(inputs, 128, &mut values),
            first: Layer::read(128, 128, &mut values),
            second: Layer::read(128, 128, &mut values),
            policy: Layer::read(128, ACTIONS, &mut values),
            value: Layer::read(128, 1, &mut values),
        };
        assert!(values.next().is_none());
        model
    }
    pub fn infer(&self, x: &[f32]) -> ([f32; ACTIONS], f32) {
        assert_eq!(x.len(), self.stem.input);
        let mut h = [0f32; 128];
        let mut a = [0f32; 128];
        let mut b = [0f32; 128];
        self.stem.apply(x, &mut h);
        h.iter_mut().for_each(|x| *x = x.max(0.0));
        self.first.apply(&h, &mut a);
        a.iter_mut().for_each(|x| *x = x.max(0.0));
        self.second.apply(&a, &mut b);
        for i in 0..128 {
            h[i] = (h[i] + b[i]).max(0.0);
        }
        let mut policy = [0f32; ACTIONS];
        let mut value = [0f32; 1];
        self.policy.apply(&h, &mut policy);
        self.value.apply(&h, &mut value);
        if self.stem.input == 322 {
            value[0] += x[INPUTS..]
                .iter()
                .zip(super::value_weights::WEIGHTS)
                .map(|(x, w)| *x * w as f32)
                .sum::<f32>();
        }
        (policy, value[0])
    }
}
#[cfg(not(all(feature = "external-model-only", target_arch = "wasm32")))]
fn model() -> &'static Model {
    static MODEL: OnceLock<Model> = OnceLock::new();
    MODEL.get_or_init(|| Model::from_bytes(include_bytes!("models/e25.bin")))
}
#[cfg(all(feature = "external-model-only", target_arch = "wasm32"))]
fn model() -> &'static Model {
    panic!("embedded neural checkpoints are disabled in this build")
}
struct Edge<A = Action> {
    action: A,
    prior: f64,
    visits: u32,
    sum: f64,
}
struct Node<A = Action> {
    edges: Vec<Edge<A>>,
    visits: u32,
    value: f64,
}
struct PendingLeaf<O, A, K> {
    observation: O,
    legal: Option<Vec<A>>,
    key: Option<K>,
    seat: usize,
    path: Vec<(usize, usize, usize)>,
}
type PendingEnvironmentLeaf<E> = PendingLeaf<
    <E as crate::environment::Environment>::Observation,
    <E as crate::environment::Environment>::Action,
    (<E as crate::environment::Environment>::Key, u64),
>;
const SEARCH_ACTION_CAPACITY: usize = 81;
impl<A> Node<A> {
    fn challenger(&self, minimum_prior_ratio: f64) -> Option<&Edge<A>> {
        let incumbent = self.edges.iter().find(|edge| edge.visits == 1)?;
        self.edges.iter()
            .filter(|edge| edge.visits == 0 && edge.prior >= incumbent.prior * minimum_prior_ratio)
            .max_by(|a, b| a.prior.total_cmp(&b.prior))
    }

    /// Appendix D mixed value; unvisited actions have no invented empirical Q.
    fn mixed_value(&self) -> f64 {
        let n: u32 = self.edges.iter().map(|e| e.visits).sum();
        if n == 0 {
            return self.value;
        }
        let mass: f64 = self
            .edges
            .iter()
            .filter(|e| e.visits > 0)
            .map(|e| e.prior.max(f64::MIN_POSITIVE))
            .sum();
        let weighted: f64 = self
            .edges
            .iter()
            .filter(|e| e.visits > 0)
            .map(|e| e.prior.max(f64::MIN_POSITIVE) * e.sum / f64::from(e.visits) / mass)
            .sum();
        (self.value + f64::from(n) * weighted) / f64::from(n + 1)
    }
    fn completed_scores(&self, cvisit: f64, cscale: f64) -> [f64; SEARCH_ACTION_CAPACITY] {
        let mut scores = [0.0; SEARCH_ACTION_CAPACITY];
        let mixed = self.mixed_value();
        let mut lo = f64::INFINITY;
        let mut hi = f64::NEG_INFINITY;
        let mut max_visits = 0;
        for (i, e) in self.edges.iter().enumerate() {
            let q = if e.visits == 0 {
                mixed
            } else {
                e.sum / f64::from(e.visits)
            };
            scores[i] = q;
            lo = lo.min(q);
            hi = hi.max(q);
            max_visits = max_visits.max(e.visits);
        }
        let scale = (cvisit + f64::from(max_visits)) * cscale / (hi - lo).max(1e-8);
        for (i, e) in self.edges.iter().enumerate() {
            scores[i] = e.prior.max(f64::MIN_POSITIVE).ln() + scale * (scores[i] - lo);
        }
        scores
    }
    fn improved_policy(&self, cvisit: f64, cscale: f64) -> [f64; SEARCH_ACTION_CAPACITY] {
        let mut policy = self.completed_scores(cvisit, cscale);
        let max = policy[..self.edges.len()]
            .iter()
            .copied()
            .fold(f64::NEG_INFINITY, f64::max);
        let mut total = 0.0;
        for v in &mut policy[..self.edges.len()] {
            *v = (*v - max).exp();
            total += *v;
        }
        for v in &mut policy[..self.edges.len()] {
            *v /= total;
        }
        policy
    }
}

/// Diagnostic root labels. Values are acting-player win credits, not signed values.
/// Unvisited edges have no Q label. Capturing these labels changes no search choice.
#[derive(Clone, Debug, PartialEq)]
pub struct SearchTargets {
    pub visits: [u32; ACTIONS],
    pub q: [Option<f32>; ACTIONS],
    pub root_value: f32,
    pub network_value: f32,
}



fn change_probability(node:&Node,o:&Observation,stage:usize)->f64{
    let w:[[f64;33];5]=[[-1.915047287940979, 1.4351884126663208, -1.1133596897125244, 0.11410519480705261, -1.2267593145370483, 0.1563039869070053, -0.5855628848075867, -2.0787501335144043, 0.0520896390080452, 0.538975715637207, -0.17602388560771942, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.7222322225570679, 0.0, 0.7090338468551636, -0.19872181117534637, 0.0, 0.0, -1.9150470495224], [-2.1141161918640137, 1.02152681350708, -1.1323050260543823, 0.10070888698101044, -1.2357501983642578, 0.6290768384933472, -0.8273003101348877, -1.9285998344421387, 0.0830022543668747, 0.6360376477241516, 0.20346960425376892, -1.9116848707199097, 0.6603639721870422, -0.7340713143348694, 0.6641007661819458, -0.22397220134735107, -4.511713027954102, 3.6923346519470215, 1.7513009309768677, -0.9925838112831116, -0.36818385124206543, -2.125603437423706, 0.042326509952545166, -4.065018653869629, -0.3899664282798767, 0.6035390496253967, 0.8384401202201843, -0.13693034648895264, 0.13996300101280212, -0.34743499755859375, -0.3154074549674988, -1.5800148248672485, -0.9768107533454895], [-2.075911521911621, 0.29524117708206177, -1.0034453868865967, 0.22361673414707184, -0.14489810168743134, 0.6636720895767212, -0.6933144927024841, -1.8912161588668823, 0.06844763457775116, 0.5611214637756348, 0.30759701132774353, -1.9734749794006348, 1.1451488733291626, -0.9375286102294922, 0.05433402210474014, -0.42233094573020935, -9.098394393920898, 3.9365391731262207, 3.7972896099090576, -0.14677096903324127, 4.288721561431885, -2.3034238815307617, -3.8905861377716064, -4.685115814208984, -1.2880724668502808, 1.445233941078186, 0.290596067905426, 2.6995162963867188, -0.18556687235832214, -0.3911328911781311, -0.19986499845981598, -1.2747684717178345, -0.9989786148071289], [-2.1541898250579834, -0.336273193359375, -0.9230940341949463, 0.21699021756649017, 0.7690086364746094, 1.1420526504516602, -0.6222054958343506, -1.8971978425979614, 0.04740017652511597, 0.4102654755115509, 0.260846883058548, -2.309330701828003, 3.388455390930176, -1.5080796480178833, 0.47513577342033386, -0.1533215343952179, -12.675418853759766, 4.9302978515625, 3.870244026184082, 1.6348729133605957, 7.470010280609131, -1.3663387298583984, -8.134268760681152, -5.942022800445557, -1.4375712871551514, 1.9997693300247192, -0.5501262545585632, 4.0646233558654785, -0.29333096742630005, -0.35925182700157166, 0.311588317155838, -0.1404666304588318, -0.7536585927009583], [-2.1783833503723145, -0.14666104316711426, -0.9317088723182678, 0.13589581847190857, 0.5590131282806396, 1.3687262535095215, -0.7557744979858398, -1.6670891046524048, -0.002120048040524125, 0.3049456477165222, 0.30136850476264954, -2.670175313949585, 5.062276363372803, -1.9460047483444214, 0.17772746086120605, -0.49076220393180847, -18.497346878051758, -8.150487899780273, 7.969369411468506, 2.7233774662017822, 6.692354202270508, -0.13913333415985107, -9.058695793151855, -10.915740013122559, -7.038176536560059, 1.8198539018630981, -0.5513635277748108, 7.356141090393066, -0.4606766700744629, -0.2900378704071045, 0.5018029808998108, 0.045506540685892105, -0.46739649772644043]];
    let b:[f64;5]=[1.0256145000457764, 1.7659411430358887, 1.1989490985870361, -0.40451502799987793, -1.3134639263153076];
    let cmp=|a:&Edge,b:&Edge|a.visits.cmp(&b.visits).then_with(||a.prior.total_cmp(&b.prior));
    let (i,first)=node.edges.iter().enumerate().max_by(|a,b|cmp(a.1,b.1)).unwrap();
    let Some(second)=node.edges.iter().enumerate().filter(|(j,_)|*j!=i).map(|(_,e)|e).max_by(|a,b|cmp(a,b))else{return 0.;};
    let mut buy_mass=0.;let mut h=0.;let mut sum=0.;let mut alt=-2.0_f64;let mut width=0.;
    let mut total=0.;
    for (k,e) in node.edges.iter().enumerate(){
        total+=f64::from(e.visits);
        h-=e.prior*e.prior.max(1e-9).ln();
        sum+=e.sum;
        if i!=k && e.visits>0{
            width+=1.;
            alt=alt.max(e.sum/f64::from(e.visits));
        }
        if matches!(e.action, Action::BuyVisible(_)|Action::BuyReserved(_)){buy_mass+=e.prior;}
    }
    let _=buy_mass;
    let p=first.prior;let p2=second.prior;
    let lead=first.sum/f64::from(first.visits.max(1));
    let has=second.visits>0;
    let adv=if has{(lead-second.sum/f64::from(second.visits)).clamp(-0.25,0.25)}else{0.};
    let worst=if has{(lead-alt).clamp(-0.25,0.25)}else{0.};
    let t=f64::from(o.turns)/60.;
    let buy=if matches!(first.action,Action::BuyVisible(_)|Action::BuyReserved(_)){1.}else{0.};
    let reserve=if matches!(first.action,Action::ReserveVisible(_)|Action::ReserveDeck(_)){1.}else{0.};
    let frac=f64::from(first.visits)/total.max(1.);
    let runner=f64::from(second.visits)/total.max(1.);
    let gap=frac-runner;
    let drift=if total>1.{(sum/total-node.value).clamp(-0.35,0.35)}else{0.};
    let qlead=if total>1.{(lead-node.value).clamp(-0.35,0.35)}else{0.};
    let x=[p,p2,p-p2,h,p*p,t,t*t,(node.value-0.5).abs(),f64::from(o.current),buy,reserve,
            frac,runner,gap,gap*gap,gap*p,adv,adv*gap,adv.abs(),drift,drift.abs(),qlead,qlead.abs(),
            worst,worst.abs(),t*gap,t*p,t*adv,t*reserve,t*buy,if has{1.}else{0.},width/8.,p-frac];
    let z=b[stage]+w[stage].iter().zip(x).map(|(a,v)|a*v).sum::<f64>();
    1./(1.+(-z).exp())
}
fn cost_probability(node:&Node,o:&Observation,stage:usize)->f64{
    let w:[[f64;33];5]=[[-0.5207700133323669, 1.1335899829864502, -0.4003773331642151, 0.36967918276786804, -2.518869638442993, -0.7483319640159607, 0.930938184261322, -2.26916766166687, 0.08828674256801605, 0.41507697105407715, -0.11781571805477142, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.8161369562149048, 0.0, 0.5924813151359558, 0.04476301744580269, 0.0, 0.0, -0.5207698941230774], [-0.5368310809135437, 0.7019311785697937, -0.34863483905792236, 0.37477755546569824, -1.8624224662780762, -0.20340211689472198, 0.5064244866371155, -2.025801181793213, 0.10092821717262268, 0.506977379322052, 0.19007158279418945, -0.7798803448677063, 0.24639135599136353, -0.29450517892837524, 0.5901062488555908, -1.2343811988830566, -2.1813600063323975, 0.04097551479935646, 1.4945884943008423, -1.0064221620559692, -0.2221723198890686, -1.8986088037490845, 0.1050034612417221, -2.8398711681365967, 0.3562279939651489, 0.6121417284011841, 0.9713765978813171, 0.44275978207588196, 0.12667085230350494, -0.1411704570055008, -0.2673598825931549, -1.5806031227111816, 0.2273028939962387], [-0.7775194644927979, 0.08941369503736496, -0.3727898895740509, 0.4428362250328064, -0.20351020991802216, 0.2449919432401657, 0.3040970265865326, -1.9389004707336426, 0.10059067606925964, 0.4868755042552948, 0.2963300943374634, -0.8201149106025696, 0.5065805912017822, -0.3952581584453583, -0.3456987738609314, -1.5136483907699585, -4.855030536651611, -0.23537734150886536, 3.6430487632751465, 0.59325110912323, 3.340583324432373, -3.3041508197784424, -2.6168954372406006, -3.7673730850219727, -0.8628268837928772, 1.5196455717086792, 0.13504824042320251, 2.111328363418579, -0.2187822312116623, -0.2736813426017761, -0.2470749318599701, -1.1545493602752686, -0.18135344982147217], [-1.0220657587051392, -0.21651028096675873, -0.42932429909706116, 0.42419207096099854, 0.6687296032905579, 0.7852105498313904, 0.006025339942425489, -1.8711881637573242, 0.07124345004558563, 0.36875566840171814, 0.2491186261177063, -1.2185614109039307, 2.5093436241149902, -0.914257824420929, -0.17488768696784973, -0.839907705783844, -7.787004470825195, -0.14579957723617554, 4.267612457275391, 2.7813403606414795, 5.1034111976623535, -3.001253843307495, -5.408944606781006, -4.998051643371582, -1.3559095859527588, 2.1508989334106445, -0.48764094710350037, 3.812586545944214, -0.28181734681129456, -0.2728597819805145, 0.3350619077682495, -0.06982174515724182, -0.07238331437110901], [-1.4274784326553345, -0.4540570080280304, -0.5526794791221619, 0.1571487933397293, 0.542549192905426, 1.091373085975647, -0.4842865765094757, -1.504093050956726, 0.0350809209048748, 0.2981218695640564, 0.2907836437225342, -1.9000908136367798, 3.769871234893799, -1.410374402999878, -0.5457773208618164, -0.9080417156219482, -13.77977180480957, -11.762825012207031, 5.972691535949707, 2.614384174346924, 4.422600269317627, -0.8454791307449341, -6.107570171356201, -9.464945793151855, -5.170456886291504, 1.9451453685760498, -0.06531056761741638, 9.899812698364258, -0.45053526759147644, -0.2994466722011566, 0.7516014575958252, 0.0569065697491169, -0.034271445125341415]];
    let b:[f64;5]=[-2.072439432144165, -1.3853116035461426, -1.8382036685943604, -3.406125783920288, -3.718003749847412];
    let cmp=|a:&Edge,b:&Edge|a.visits.cmp(&b.visits).then_with(||a.prior.total_cmp(&b.prior));
    let (i,first)=node.edges.iter().enumerate().max_by(|a,b|cmp(a.1,b.1)).unwrap();
    let Some(second)=node.edges.iter().enumerate().filter(|(j,_)|*j!=i).map(|(_,e)|e).max_by(|a,b|cmp(a,b))else{return 0.;};
    let mut buy_mass=0.;let mut h=0.;let mut sum=0.;let mut alt=-2.0_f64;let mut width=0.;
    let mut total=0.;
    for (k,e) in node.edges.iter().enumerate(){
        total+=f64::from(e.visits);
        h-=e.prior*e.prior.max(1e-9).ln();
        sum+=e.sum;
        if i!=k && e.visits>0{
            width+=1.;
            alt=alt.max(e.sum/f64::from(e.visits));
        }
        if matches!(e.action, Action::BuyVisible(_)|Action::BuyReserved(_)){buy_mass+=e.prior;}
    }
    let _=buy_mass;
    let p=first.prior;let p2=second.prior;
    let lead=first.sum/f64::from(first.visits.max(1));
    let has=second.visits>0;
    let adv=if has{(lead-second.sum/f64::from(second.visits)).clamp(-0.25,0.25)}else{0.};
    let worst=if has{(lead-alt).clamp(-0.25,0.25)}else{0.};
    let t=f64::from(o.turns)/60.;
    let buy=if matches!(first.action,Action::BuyVisible(_)|Action::BuyReserved(_)){1.}else{0.};
    let reserve=if matches!(first.action,Action::ReserveVisible(_)|Action::ReserveDeck(_)){1.}else{0.};
    let frac=f64::from(first.visits)/total.max(1.);
    let runner=f64::from(second.visits)/total.max(1.);
    let gap=frac-runner;
    let drift=if total>1.{(sum/total-node.value).clamp(-0.35,0.35)}else{0.};
    let qlead=if total>1.{(lead-node.value).clamp(-0.35,0.35)}else{0.};
    let x=[p,p2,p-p2,h,p*p,t,t*t,(node.value-0.5).abs(),f64::from(o.current),buy,reserve,
            frac,runner,gap,gap*gap,gap*p,adv,adv*gap,adv.abs(),drift,drift.abs(),qlead,qlead.abs(),
            worst,worst.abs(),t*gap,t*p,t*adv,t*reserve,t*buy,if has{1.}else{0.},width/8.,p-frac];
    let z=b[stage]+w[stage].iter().zip(x).map(|(a,v)|a*v).sum::<f64>();
    1./(1.+(-z).exp())
}

fn matched_edge(root:&Node,c:f64,fpu:f64)->&Edge{
    let rate=c*f64::from(root.visits+1).sqrt();
    root.edges.iter().max_by(|a,b|{
        let score=|x:&Edge|{
            let q=if x.visits==0{root.value-fpu}else{x.sum/f64::from(x.visits)};
            q+rate*x.prior/f64::from(1+x.visits)
        };
        score(a).total_cmp(&score(b))
    }).unwrap()
}

fn reconsider<'a>(node:&'a Node, top:&'a Edge, sequence:&[Action], turns:u32)->&'a Edge{
    let len=sequence.len();
    if len<32 || top.visits==0{return top;}
    let k=len as f64;
    let count=|e:&Edge|sequence[..len/2].iter().filter(|&&a|a==e.action).count() as f64;
    let na=f64::from(top.visits);
    let ua=count(top);
    let qa=top.sum/na;
    let pa=top.prior;
    let t=f64::from(turns)/60.;
    let w:[f64;26]=[-1.6289130449295044, 6.171936988830566, -2.3798458576202393, 2.5133707523345947, 12.766460418701172, 0.9636767506599426, 0.043890077620744705, 53.81563949584961, 14.948803901672363, 0.5151248574256897, 0.3060905635356903, 5.4194416999816895, -0.4375278353691101, -2.8648266792297363, 2.55324649810791, 0.5087209939956665, 0.11239337176084518, -0.6065711379051208, -11.049270629882812, 4.091764450073242, 0.6481325030326843, -0.26500940322875977, -0.16912126541137695, 0.28682076930999756, -5.309545516967773, 8.690604209899902];
    let mut picked=top;
    let mut margin=0.;
    for other in &node.edges{
        if other.action==top.action || other.visits<2 {continue;}
        let nb=f64::from(other.visits);
        let ub=count(other);
        let pb=other.prior;
        let lead=(na-nb)/k;
        let adv=(other.sum/nb-qa).clamp(-0.3,0.3);
        let trend=2.*(nb-ub-na+ua)/k;
        let rp=(pb.max(1e-8).ln()-pa.max(1e-8).ln()).clamp(-8.,8.);
        let flag=|b:bool|if b{1.}else{0.};
        let x=[na/k,nb/k,lead,lead*lead,adv,adv*lead,adv.abs(),adv*nb/k,adv*na/k,trend,
            trend*lead,trend*adv,trend*trend,pa,pb,rp,rp*adv,rp*lead,t*adv,t*lead,t*trend,
            flag(ub==0.),flag(ua==na),flag(ub==nb),(qa-0.5).powi(2),adv*(qa-0.5).abs()];
        let logit=-1.5787893533706665+w.iter().zip(x).map(|(a,b)|a*b).sum::<f64>();
        if logit>margin{margin=logit;picked=other;}
    }
    picked
}
pub struct NeuralAgent {
    pub forced_count:u64,pub prior_value:Option<f64>,pub gate_profile:u32, pub available:u32, pub buckets:[u64;11],
    pub clock: Option<fn() -> f64>,
    deadline_ms: Option<f64>,
    rng: Rng,
    config: SearchConfig,
    history: VecDeque<Observation>,
    public_events: VecDeque<[f32; 32]>,
    simulations: u64,
    calls: u64,
    pub logistic: bool,
    pub enhanced: bool,
    pub expert: bool,
    pub self_play: bool,
    pub transferred: bool,
    pub external_model: Option<&'static super::transfer::Model>,
    pub cpuct: f64,
    pub fpu_reduction: f64,
    pub uniform_prior: f64,
    pub dynamic_fpu: bool,
    pub world_pool: usize,
    /// Optionally reserve the second canonical PUCT simulation for a close challenger.
    pub root_challenger_ratio: Option<f64>,
    pub root_challenger_probed: bool,
    /// Opt-in leaf batch size for observation-only environment search.
    pub inference_batch_size: usize,
    /// Number of search waves observed at each request count.
    pub inference_batch_histogram: [u64; 9],
    /// Requests for an information set already queued in the same wave.
    pub duplicate_leaf_inferences: u64,
    #[cfg(test)]
    force_batch_search: bool,
    /// Deterministic chance universes cycled across native root simulations.
    /// Zero preserves the ordinary per-transition random refill behavior.
    pub chance_universes: usize,
    pub rollout_depth: u32,
    pub persistent: bool,
    /// Gumbel planning with completed-Q policy targets (E72).
    pub root_only: bool,
    pub belief_root: bool,
    pub belief_calls: u64,
    root_evaluation: bool,
    pub correction_calls: u64,
    pub gumbel: bool,
    pub gumbel_noise: f64,
    pub gumbel_max_considered: usize,
    pub gumbel_cvisit: f64,
    pub gumbel_cscale: f64,
    cached_nodes: Vec<Node>,
    cached_index: HashMap<([u8; 192], u64), usize>,
    root_policy: Option<[f32; ACTIONS]>,
    root_value: Option<f32>,
    pub capture_search_targets: bool,
    pub search_targets: Option<SearchTargets>,
}
impl NeuralAgent {
    /// Change an opt-in self-play cap. This does not reset policy RNG or history.
    pub fn set_search_iterations(&mut self, iterations: u32) {
        assert!(self.config.time_budget.is_none());
        self.config.iterations = iterations;
    }
    pub fn new(seed: u64, config: SearchConfig) -> Self {
        Self {
            forced_count:0,prior_value:None,gate_profile:0, available:0, buckets:[0;11], clock: None,
            deadline_ms: None,
            rng: Rng::new(seed),
            config,
            history: VecDeque::new(),
            public_events: VecDeque::new(),
            simulations: 0,
            calls: 0,
            logistic: false,
            enhanced: false,
            expert: false,
            self_play: false,
            transferred: false,
            external_model: None,
            cpuct: 1.5,
            fpu_reduction: 0.0,
            uniform_prior: 0.02,
            dynamic_fpu: false,
            world_pool: 0,
            root_challenger_ratio: None,
            root_challenger_probed: false,
            inference_batch_size: 1,
            inference_batch_histogram: [0; 9],
            duplicate_leaf_inferences: 0,
            #[cfg(test)]
            force_batch_search: false,
            chance_universes: 0,
            rollout_depth: 0,
            persistent: false,
            root_only: false,
            belief_root: false,
            belief_calls: 0,
            root_evaluation: false,
            correction_calls: 0,
            gumbel: false,
            gumbel_noise: 0.0,
            gumbel_max_considered: 16,
            gumbel_cvisit: 50.0,
            gumbel_cscale: 0.1,
            cached_nodes: Vec::new(),
            cached_index: HashMap::new(),
            root_policy: None,
            root_value: None,
            capture_search_targets: false,
            search_targets: None,
        }
    }
    fn history_hash(&self) -> u64 {
        if !self.external_model.is_some_and(|m| m.uses_history_bridge()) {
            return 0;
        }
        self.public_events
            .iter()
            .flatten()
            .fold(0xcbf29ce484222325u64, |h, v| {
                (h ^ u64::from(v.to_bits())).wrapping_mul(0x100000001b3)
            })
    }
    pub fn observe_event(&mut self, event: [f32; 32]) {
        if self.public_events.len() == 16 {
            self.public_events.pop_front();
        }
        self.public_events.push_back(event);
    }
    fn history_tensor(&self, current: u8) -> [[f32; 32]; 16] {
        let mut result = [[0.0; 32]; 16];
        for (target, event) in result[16 - self.public_events.len()..]
            .iter_mut()
            .zip(&self.public_events)
        {
            *target = *event;
            target[1] = f32::from(event[1] != f32::from(current));
        }
        result
    }
    fn apply_environment<E: crate::environment::Environment>(
        &mut self,
        state: &mut E::State,
        action: E::Action,
        chance_seed: Option<u64>,
    ) -> Option<VecDeque<[f32; 32]>> {
        if !self.external_model.is_some_and(|m| m.uses_history_bridge()) {
            E::apply_with_chance_seed(state, action, &mut self.rng, chance_seed);
            return None;
        }
        let old = self.public_events.clone();
        let actor = E::current(state);
        let before = E::observe(state, actor);
        E::apply_with_chance_seed(state, action, &mut self.rng, chance_seed);
        let after = E::observe(state, actor);
        let event = if self
            .external_model
            .is_some_and(|m| m.uses_full_public_history())
        {
            E::full_public_event(&before, action, &after)
        } else {
            E::public_event(&before, action, &after)
        };
        self.observe_event(event);
        Some(old)
    }
    fn make_chance_seeds(&mut self) -> Vec<u64> {
        if self.chance_universes == 0 {
            return Vec::new();
        }
        (0..self.chance_universes)
            .map(|_| self.rng.next_u64().max(1))
            .collect()
    }
    fn chance_seed_for(seeds: &[u64], simulation: usize) -> Option<u64> {
        (!seeds.is_empty()).then(|| seeds[simulation % seeds.len()])
    }
    fn restore_history(&mut self, old: Option<VecDeque<[f32; 32]>>) {
        if let Some(old) = old {
            self.public_events = old;
        }
    }
    fn tree_key(&self, o: &Observation) -> ([u8; 192], u64) {
        let mut bytes = key(o);
        if self.transferred {
            // Unlike E26, the transferred network has a turn-counter input.
            bytes[188..192].copy_from_slice(&o.turns.to_le_bytes());
        }
        (bytes, self.history_hash())
    }
    pub(super) fn leaf(&mut self, o: &Observation) -> ([f32; ACTIONS], f64) {
        self.calls += 1;
        if self.transferred {
            if o.turns >= 124 {
                return (
                    [0.0; ACTIONS],
                    super::learned::predict(o, o.viewer as usize, &super::value_weights::WEIGHTS),
                );
            }
            let mut x = super::transfer::encode(o, &mut self.rng);
            if self.belief_root && self.root_evaluation {
                x = super::belief::moments(&x, &super::transfer::public_context(o)).0;
                self.belief_calls += 1;
            }
            let model = self.external_model.unwrap_or_else(model_transferred);
            let (policy, values) = if self.root_only && !self.root_evaluation {
                model.infer_base(&x)
            } else if model.needs_public_context() {
                if model.has_correction() {
                    self.correction_calls += 1;
                }
                model.infer_with_history(
                    &x,
                    &super::transfer::public_context(o),
                    false,
                    &self.history_tensor(o.current),
                    &crate::public_history::canonical_pool(o),
                )
            } else {
                if model.has_correction() {
                    self.correction_calls += 1;
                }
                model.infer(&x)
            };
            let seat = usize::from(o.viewer != o.current);
            return (
                super::transfer::policy_logits(&policy),
                (f64::from(values[seat]) + 1.0) / 2.0,
            );
        }
        let (p, v) = if self.self_play {
            model_self_play().infer(&super::neural::enhanced_features(o))
        } else if self.expert {
            model_expert().infer(&super::neural::enhanced_features(o))
        } else if self.enhanced {
            model_v2().infer(&super::neural::enhanced_features(o))
        } else {
            model().infer(&features(o))
        };
        if self.logistic {
            return (
                p,
                super::learned::predict(o, o.viewer as usize, &super::value_weights::WEIGHTS),
            );
        }
        (p, 1.0 / (1.0 + f64::from(-v.clamp(-30.0, 30.0)).exp()))
    }
    fn expand_root_environment<E: crate::environment::Environment>(
        &mut self,
        o: &E::Observation,
        legal: &[E::Action],
    ) -> Node<E::Action>
    where
        Self: crate::environment::PolicyValue<E>,
    {
        assert!(!self.root_evaluation);
        self.root_evaluation = true;
        let node = self.expand_environment::<E>(o, legal);
        self.root_evaluation = false;
        node
    }
    fn expand_environment<E: crate::environment::Environment>(
        &mut self,
        o: &E::Observation,
        legal: &[E::Action],
    ) -> Node<E::Action>
    where
        Self: crate::environment::PolicyValue<E>,
    {
        let (policy, value) = <Self as crate::environment::PolicyValue<E>>::evaluate(self, o);
        let logits = policy.as_ref();
        let max = legal
            .iter()
            .map(|&a| logits[E::action_index(a)])
            .fold(f32::NEG_INFINITY, f32::max);
        let weights: Vec<_> = legal
            .iter()
            .map(|&a| f64::from((logits[E::action_index(a)] - max).exp()))
            .collect();
        let total: f64 = weights.iter().sum();
        Node {
            edges: legal
                .iter()
                .zip(weights)
                .map(|(&action, w)| Edge {
                    action,
                    prior: (1.0 - self.uniform_prior) * w / total
                        + self.uniform_prior / legal.len() as f64,
                    visits: 0,
                    sum: 0.0,
                })
                .collect(),
            visits: 0,
            value,
        }
    }
    fn rollout_environment<E: crate::environment::Environment>(
        &mut self,
        state: &E::State,
        chance_seed: Option<u64>,
    ) -> [f64; 2]
    where
        Self: crate::environment::PolicyValue<E>,
    {
        let seat = E::current(state);
        let mut s = state.clone();
        let start = E::turns(&s);
        for _ in 0..self.rollout_depth * 4 {
            if E::rewards(&s).is_some()
                || E::turns(&s) == u32::MAX
                || (E::turns(&s) - start >= self.rollout_depth && E::main(&s))
            {
                break;
            }
            let actions = E::legal(&s);
            let legal = actions.as_ref();
            if legal.is_empty() {
                break;
            }
            let o = E::observe(&s, E::current(&s));
            E::apply_with_chance_seed(
                &mut s,
                <Self as crate::environment::PolicyValue<E>>::rollout_action(self, &o, legal),
                &mut self.rng,
                chance_seed,
            );
        }
        if let Some(r) = E::rewards(&s) {
            return r;
        }
        let (_, v) =
            <Self as crate::environment::PolicyValue<E>>::evaluate(self, &E::observe(&s, seat));
        let mut values = [1.0 - v; 2];
        values[seat] = v;
        values
    }
    fn gumbel_root<E: crate::environment::Environment>(
        &mut self,
        o: &E::Observation,
        root: usize,
        nodes: &mut Vec<Node<E::Action>>,
        index: &mut HashMap<(E::Key, u64), usize>,
        worlds: &[E::State],
    ) -> usize
    where
        Self: crate::environment::PolicyValue<E>,
    {
        assert!(!self.persistent, "Gumbel requires a fresh root budget");
        let budget = self.config.iterations as usize;
        let mut noise = [0.0; SEARCH_ACTION_CAPACITY];
        for v in &mut noise[..nodes[root].edges.len()] {
            if self.gumbel_noise > 0.0 {
                let u = ((self.rng.next_u64() >> 11) as f64 + 0.5) / (1u64 << 53) as f64;
                *v = -(-u.ln()).ln() * self.gumbel_noise;
            }
        }
        let mut active: Vec<_> = (0..nodes[root].edges.len()).collect();
        active.sort_by(|&a, &b| {
            (noise[b] + nodes[root].edges[b].prior.max(f64::MIN_POSITIVE).ln())
                .total_cmp(&(noise[a] + nodes[root].edges[a].prior.max(f64::MIN_POSITIVE).ln()))
        });
        if budget == 0 {
            return active[0];
        }
        let chance_seeds = self.make_chance_seeds();
        let mut considered = active.len().min(self.gumbel_max_considered).min(budget);
        while considered > 1
            && budget / ((usize::BITS - (considered - 1).leading_zeros()) as usize) < considered
        {
            considered -= 1;
        }
        active.truncate(considered);
        let mut remaining = budget;
        let mut simulation = 0usize;
        'search: while remaining > 0 {
            let phases = if active.len() == 1 {
                1
            } else {
                (usize::BITS - (active.len() - 1).leading_zeros()) as usize
            };
            let allocation = remaining / phases;
            for turn in 0..allocation {
                if simulation > 0
                    && self
                        .deadline_ms
                        .zip(self.clock)
                        .is_some_and(|(deadline, clock)| clock() >= deadline)
                {
                    let scores =
                        nodes[root].completed_scores(self.gumbel_cvisit, self.gumbel_cscale);
                    active.sort_by(|&a, &b| {
                        (noise[b] + scores[b]).total_cmp(&(noise[a] + scores[a]))
                    });
                    break 'search;
                }
                let edge = active[turn % active.len()];
                let mut state = if worlds.is_empty() {
                    E::determinize(o, &mut self.rng)
                } else {
                    worlds[simulation % worlds.len()].clone()
                };
                let seat = E::current(&state);
                let old = E::turns(&state);
                let chance_seed = Self::chance_seed_for(&chance_seeds, simulation);
                let old_history = self.apply_environment::<E>(
                    &mut state,
                    nodes[root].edges[edge].action,
                    chance_seed,
                );
                let depth = self.config.depth.max(1) - u32::from(E::turns(&state) != old);
                let values =
                    self.simulate_environment::<E>(&mut state, depth, nodes, index, chance_seed, None);
                self.restore_history(old_history);
                nodes[root].visits += 1;
                nodes[root].edges[edge].visits += 1;
                nodes[root].edges[edge].sum += values[seat];
                self.simulations += 1;
                simulation += 1;
            }
            remaining -= allocation;
            let scores = nodes[root].completed_scores(self.gumbel_cvisit, self.gumbel_cscale);
            active.sort_by(|&a, &b| (noise[b] + scores[b]).total_cmp(&(noise[a] + scores[a])));
            if active.len() > 1 {
                active.truncate(active.len().div_ceil(2));
            }
        }
        active[0]
    }
    fn simulate_environment<E: crate::environment::Environment>(
        &mut self,
        state: &mut E::State,
        depth: u32,
        nodes: &mut Vec<Node<E::Action>>,
        index: &mut HashMap<(E::Key, u64), usize>,
        chance_seed: Option<u64>,
        root_action: Option<E::Action>,
    ) -> [f64; 2]
    where
        Self: crate::environment::PolicyValue<E>,
    {
        if let Some(r) = E::rewards(state) {
            return r;
        }
        let seat = E::current(state);
        let o = E::observe(state, seat);
        if depth == 0 || E::turns(state) == u32::MAX {
            let (_, v) = <Self as crate::environment::PolicyValue<E>>::evaluate(self, &o);
            let mut r = [1.0 - v; 2];
            r[seat] = v;
            return r;
        }
        let actions = E::legal(state);
        let legal = actions.as_ref();
        if legal.is_empty() {
            let (_, v) = <Self as crate::environment::PolicyValue<E>>::evaluate(self, &o);
            let mut r = [1.0 - v; 2];
            r[seat] = v;
            return r;
        }
        if !E::main(state) {
            let choices = <Self as crate::environment::PolicyValue<E>>::choices(&o, legal);
            let action = <Self as crate::environment::PolicyValue<E>>::rollout_action(
                self,
                &o,
                choices.as_deref().unwrap_or(legal),
            );
            let old = E::turns(state);
            let old_history = self.apply_environment::<E>(state, action, chance_seed);
            let values = self.simulate_environment::<E>(
                state,
                depth - u32::from(E::turns(state) != old),
                nodes,
                index,
                chance_seed,
                None,
            );
            self.restore_history(old_history);
            return values;
        }
        if let Some(v)=<Self as crate::environment::PolicyValue<E>>::solved(self,&o,legal){
            let mut reward=[1.-v;2];
            reward[seat]=v;
            return reward;
        }
        let key = (E::key(&o, self.transferred), self.history_hash());
        let i = if let Some(&i) = index.get(&key) {
            i
        } else {
            let choices = <Self as crate::environment::PolicyValue<E>>::restricted(self,&o,legal);
            let mut node = self.expand_environment::<E>(&o, choices.as_deref().unwrap_or(legal));
            if self.rollout_depth > 0 {
                node.value = self.rollout_environment::<E>(state, chance_seed)[seat];
            }
            let mut r = [1.0 - node.value; 2];
            r[seat] = node.value;
            index.insert(key, nodes.len());
            nodes.push(node);
            return r;
        };
        let node = &nodes[i];
        let edge = if let Some(action) = root_action {
            node.edges.iter().position(|edge| edge.action == action).expect("root action is legal")
        } else if self.gumbel {
            let policy = node.improved_policy(self.gumbel_cvisit, self.gumbel_cscale);
            (0..node.edges.len())
                .max_by(|&a, &b| {
                    let score = |j: usize| {
                        policy[j] - f64::from(node.edges[j].visits) / f64::from(node.visits + 1)
                    };
                    score(a).total_cmp(&score(b))
                })
                .unwrap()
        } else {
            (0..node.edges.len())
                .max_by(|&a, &b| {
                    let score = |j: usize| {
                        let e = &node.edges[j];
                        let q = if e.visits == 0 {
                            node.value - self.fpu_reduction
                        } else {
                            e.sum / f64::from(e.visits)
                        };
                        q + self.cpuct * e.prior * f64::from(node.visits + 1).sqrt()
                            / f64::from(e.visits + 1)
                    };
                    score(a).total_cmp(&score(b))
                })
                .unwrap()
        };
        let action = node.edges[edge].action;
        debug_assert!(legal.contains(&action));
        let old = E::turns(state);
        let old_history = self.apply_environment::<E>(state, action, chance_seed);
        let values = self.simulate_environment::<E>(
            state,
            depth - u32::from(E::turns(state) != old),
            nodes,
            index,
            chance_seed,
            None,
        );
        self.restore_history(old_history);
        let node = &mut nodes[i];
        if self.dynamic_fpu {
            node.value = (f64::from(node.visits + 1) * node.value + values[seat])
                / f64::from(node.visits + 2);
        }
        node.visits += 1;
        node.edges[edge].visits += 1;
        node.edges[edge].sum += values[seat];
        values
    }
    pub(super) fn native_leaf(
        &mut self,
        o: &crate::native_environment::Observation,
    ) -> ([f32; 81], f64) {
        let world = o
            .determinize(&mut self.rng)
            .expect("valid native observation");
        self.native_world_leaf(o, &world)
    }
    fn native_world_leaf(
        &mut self,
        o: &crate::native_environment::Observation,
        world: &crate::native_environment::State,
    ) -> ([f32; 81], f64) {
        self.calls += 1;
        let model = self
            .external_model
            .expect("native environment requires frozen model");
        let mut x = if model.uses_native_noble_order() {
            world.features()
        } else {
            world.model_features()
        };
        if self.belief_root && self.root_evaluation {
            let opponent = 1 - usize::from(o.current);
            let mut context = [0.0; 7];
            for slot in 0..usize::from(o.players[opponent].reserved_count) {
                let r = o.players[opponent].reserved[slot];
                context[slot] = f32::from(!r.public);
                context[slot + 3] = f32::from(r.tier + 1) / 3.0;
                context[6] += context[slot] / 3.0;
            }
            x = super::belief::moments(&x, &context).0;
            self.belief_calls += 1;
        }
        let (policy, values) = if self.root_only && !self.root_evaluation {
            model.infer_base(&x)
        } else if model.needs_public_context() {
            if model.has_correction() {
                self.correction_calls += 1;
            }
            let opponent = 1 - usize::from(o.current);
            let mut context = [0.0; 7];
            for slot in 0..usize::from(o.players[opponent].reserved_count) {
                let r = o.players[opponent].reserved[slot];
                context[slot] = f32::from(!r.public);
                context[slot + 3] = f32::from(r.tier + 1) / 3.0;
                context[6] += context[slot] / 3.0;
            }
            model.infer_with_history(
                &x,
                &context,
                true,
                &self.history_tensor(o.current),
                &crate::public_history::native_pool(o),
            )
        } else {
            if model.has_correction() {
                self.correction_calls += 1;
            }
            model.infer(&x)
        };
        let seat = usize::from(o.viewer != o.current);
        (policy, (f64::from(values[seat]) + 1.0) / 2.0)
    }

    fn canonical_leaf_batch(&mut self, observations: &[Observation]) -> Vec<([f32; ACTIONS], f64)> {
        let Some(model) = self.external_model else {
            return observations.iter().map(|o| self.leaf(o)).collect();
        };
        if observations.iter().any(|o| o.turns >= 124) || !self.transferred {
            return observations.iter().map(|o| self.leaf(o)).collect();
        }
        assert!(!model.uses_history_bridge());
        let features: Vec<_> = observations
            .iter()
            .map(|o| super::transfer::encode(o, &mut self.rng))
            .collect();
        let contexts: Vec<_> = observations
            .iter()
            .map(super::transfer::public_context)
            .collect();
        let pools: Vec<_> = observations
            .iter()
            .map(crate::public_history::canonical_pool)
            .collect();
        let history = [[0.0; 32]; 16];
        let rows: Vec<_> = (0..observations.len())
            .map(|i| super::transfer::InferenceRow {
                features: &features[i],
                context: &contexts[i],
                native_rules: false,
                history: &history,
                pool: &pools[i],
            })
            .collect();
        self.calls += observations.len() as u64;
        model
            .infer_with_history_batch(&rows)
            .into_iter()
            .zip(observations)
            .map(|((policy, values), o)| {
                let seat = usize::from(o.viewer != o.current);
                (
                    super::transfer::policy_logits(&policy),
                    (f64::from(values[seat]) + 1.0) / 2.0,
                )
            })
            .collect()
    }

    fn native_leaf_batch(
        &mut self,
        observations: &[crate::native_environment::Observation],
    ) -> Vec<([f32; 81], f64)> {
        if observations.is_empty() {
            return Vec::new();
        }
        let Some(model) = self.external_model else {
            return observations.iter().map(|o| self.native_leaf(o)).collect();
        };
        assert!(
            !model.uses_history_bridge(),
            "batched leaf evaluation does not accept public-history models yet"
        );
        if !model.needs_public_context() || self.root_only || self.rollout_depth > 0 {
            return observations.iter().map(|o| self.native_leaf(o)).collect();
        }
        let worlds: Vec<_> = observations
            .iter()
            .map(|o| {
                o.determinize(&mut self.rng)
                    .expect("valid native observation")
            })
            .collect();
        self.calls += observations.len() as u64;
        let mut features: Vec<[f32; 392]> = worlds
            .iter()
            .map(|world| {
                if model.uses_native_noble_order() {
                    world.features()
                } else {
                    world.model_features()
                }
            })
            .collect();
        if self.belief_root && self.root_evaluation {
            for (o, x) in observations.iter().zip(&mut features) {
                let context = native_public_context(o);
                *x = super::belief::moments(x, &context).0;
                self.belief_calls += 1;
            }
        }
        let contexts: Vec<_> = observations.iter().map(native_public_context).collect();
        let histories: Vec<_> = observations
            .iter()
            .map(|o| self.history_tensor(o.current))
            .collect();
        let pools: Vec<_> = observations
            .iter()
            .map(crate::public_history::native_pool)
            .collect();
        if model.has_correction() {
            self.correction_calls += observations.len() as u64;
        }
        let rows: Vec<_> = (0..observations.len())
            .map(|i| super::transfer::InferenceRow {
                features: &features[i],
                context: &contexts[i],
                native_rules: true,
                history: &histories[i],
                pool: &pools[i],
            })
            .collect();
        model
            .infer_with_history_batch(&rows)
            .into_iter()
            .zip(observations)
            .map(|((policy, values), o)| {
                let seat = usize::from(o.viewer != o.current);
                (policy, (f64::from(values[seat]) + 1.0) / 2.0)
            })
            .collect()
    }

    #[allow(clippy::too_many_arguments)]
    fn trace_batch_environment<E: crate::environment::Environment>(
        &mut self,
        state: &mut E::State,
        depth: u32,
        nodes: &mut Vec<Node<E::Action>>,
        index: &mut HashMap<(E::Key, u64), usize>,
        chance_seed: Option<u64>,
        path: &mut Vec<(usize, usize, usize)>,
        pending_nodes: &mut [u32],
        pending_edges: &mut HashMap<(usize, usize), u32>,
        leaves: &mut Vec<PendingEnvironmentLeaf<E>>,
    ) -> Option<[f64; 2]>
    where
        Self: crate::environment::PolicyValue<E>,
    {
        if let Some(rewards) = E::rewards(state) {
            return Some(rewards);
        }
        let seat = E::current(state);
        let observation = E::observe(state, seat);
        if depth == 0 || E::turns(state) == u32::MAX {
            leaves.push(PendingLeaf {
                observation,
                legal: None,
                key: None,
                seat,
                path: path.clone(),
            });
            return None;
        }
        let actions = E::legal(state);
        let legal = actions.as_ref();
        if legal.is_empty() {
            leaves.push(PendingLeaf {
                observation,
                legal: None,
                key: None,
                seat,
                path: path.clone(),
            });
            return None;
        }
        if !E::main(state) {
            let choices =
                <Self as crate::environment::PolicyValue<E>>::choices(&observation, legal);
            let action = <Self as crate::environment::PolicyValue<E>>::rollout_action(
                self,
                &observation,
                choices.as_deref().unwrap_or(legal),
            );
            let old_turns = E::turns(state);
            let old_history = self.apply_environment::<E>(state, action, chance_seed);
            let result = self.trace_batch_environment::<E>(
                state,
                depth - u32::from(E::turns(state) != old_turns),
                nodes,
                index,
                chance_seed,
                path,
                pending_nodes,
                pending_edges,
                leaves,
            );
            self.restore_history(old_history);
            return result;
        }

        let key = (E::key(&observation, self.transferred), self.history_hash());
        let Some(&node_index) = index.get(&key) else {
            let choices =
                <Self as crate::environment::PolicyValue<E>>::choices(&observation, legal);
            leaves.push(PendingLeaf {
                observation,
                legal: Some(choices.unwrap_or_else(|| legal.to_vec())),
                key: Some(key),
                seat,
                path: path.clone(),
            });
            return None;
        };
        let edge_index = {
            let node = &nodes[node_index];
            (0..node.edges.len())
                .max_by(|&a, &b| {
                    let score = |edge_index: usize| {
                        let edge = &node.edges[edge_index];
                        let queued = f64::from(
                            pending_edges
                                .get(&(node_index, edge_index))
                                .copied()
                                .unwrap_or(0),
                        );
                        let visits = f64::from(edge.visits) + queued;
                        let q = if visits == 0.0 {
                            node.value - self.fpu_reduction
                        } else {
                            (edge.sum - queued) / visits
                        };
                        q + self.cpuct
                            * edge.prior
                            * (f64::from(node.visits + pending_nodes[node_index] + 1)).sqrt()
                            / (visits + 1.0)
                    };
                    score(a).total_cmp(&score(b))
                })
                .expect("expanded node has legal edges")
        };
        let action = nodes[node_index].edges[edge_index].action;
        debug_assert!(legal.contains(&action));
        *pending_nodes
            .get_mut(node_index)
            .expect("pending node slot") += 1;
        *pending_edges.entry((node_index, edge_index)).or_default() += 1;
        path.push((node_index, edge_index, seat));
        let old_turns = E::turns(state);
        let old_history = self.apply_environment::<E>(state, action, chance_seed);
        let result = self.trace_batch_environment::<E>(
            state,
            depth - u32::from(E::turns(state) != old_turns),
            nodes,
            index,
            chance_seed,
            path,
            pending_nodes,
            pending_edges,
            leaves,
        );
        self.restore_history(old_history);
        path.pop();
        if let Some(values) = result {
            pending_nodes[node_index] -= 1;
            let remove_edge = if let Some(queued) = pending_edges.get_mut(&(node_index, edge_index))
            {
                *queued -= 1;
                *queued == 0
            } else {
                false
            };
            if remove_edge {
                pending_edges.remove(&(node_index, edge_index));
            }
            let node = &mut nodes[node_index];
            if self.dynamic_fpu {
                node.value = (f64::from(node.visits + 1) * node.value + values[seat])
                    / f64::from(node.visits + 2);
            }
            node.visits += 1;
            node.edges[edge_index].visits += 1;
            node.edges[edge_index].sum += values[seat];
        }
        result
    }

    fn finish_batch_leaf<E: crate::environment::Environment>(
        leaf: &PendingEnvironmentLeaf<E>,
        prediction: &(<Self as crate::environment::PolicyValue<E>>::Policy, f64),
        nodes: &mut Vec<Node<E::Action>>,
        index: &mut HashMap<(E::Key, u64), usize>,
        wave_expansion_values: &mut HashMap<(E::Key, u64), f64>,
        uniform_prior: f64,
    ) -> [f64; 2]
    where
        Self: crate::environment::PolicyValue<E>,
        E::Key: Clone,
    {
        let mut value = prediction.1;
        if let (Some(legal), Some(key)) = (&leaf.legal, &leaf.key) {
            if let Some(&first_value) = wave_expansion_values.get(key) {
                // Several paths can reach one unseen information set in a
                // wave. Later rows reuse the first row's expansion value;
                // sequential search would descend after expanding the node.
                value = first_value;
            } else if let Some(&node_index) = index.get(key) {
                value = nodes[node_index].value;
            } else {
                wave_expansion_values.insert(key.clone(), value);
                let logits = prediction.0.as_ref();
                let max = legal
                    .iter()
                    .map(|&action| logits[E::action_index(action)])
                    .fold(f32::NEG_INFINITY, f32::max);
                let weights: Vec<_> = legal
                    .iter()
                    .map(|&action| f64::from((logits[E::action_index(action)] - max).exp()))
                    .collect();
                let total: f64 = weights.iter().sum();
                let node = Node {
                    edges: legal
                        .iter()
                        .zip(weights)
                        .map(|(&action, weight)| Edge {
                            action,
                            prior: (1.0 - uniform_prior) * weight / total
                                + uniform_prior / legal.len() as f64,
                            visits: 0,
                            sum: 0.0,
                        })
                        .collect(),
                    visits: 0,
                    value,
                };
                index.insert(key.clone(), nodes.len());
                nodes.push(node);
            }
        }
        let mut values = [1.0 - value; 2];
        values[leaf.seat] = value;
        values
    }

    fn select_environment_batched<E: crate::environment::Environment>(
        &mut self,
        o: &E::Observation,
        root: usize,
        nodes: &mut Vec<Node<E::Action>>,
        index: &mut HashMap<(E::Key, u64), usize>,
        worlds: &[E::State],
    ) where
        Self: crate::environment::PolicyValue<E>,
        E::Key: Clone,
    {
        let budget = self.config.iterations as usize;
        let batch_size = self.inference_batch_size.max(1);
        assert!(batch_size <= 8, "batch leaf limit is eight");
        let chance_seeds = if budget == 0 {
            Vec::new()
        } else {
            self.make_chance_seeds()
        };
        let mut completed = 0;
        while completed < budget {
            if completed > 0
                && self
                    .deadline_ms
                    .zip(self.clock)
                    .is_some_and(|(deadline, clock)| clock() >= deadline)
            {
                break;
            }
            let wave = batch_size.min(budget - completed);
            let mut leaves = Vec::with_capacity(wave);
            let mut pending_nodes = vec![0u32; nodes.len()];
            let mut pending_edges = HashMap::new();
            for offset in 0..wave {
                let simulation = completed + offset;
                let mut state = if worlds.is_empty() {
                    E::determinize(o, &mut self.rng)
                } else {
                    worlds[simulation % worlds.len()].clone()
                };
                let mut path = Vec::new();
                self.trace_batch_environment::<E>(
                    &mut state,
                    self.config.depth.max(1),
                    nodes,
                    index,
                    Self::chance_seed_for(&chance_seeds, simulation),
                    &mut path,
                    &mut pending_nodes,
                    &mut pending_edges,
                    &mut leaves,
                );
                self.simulations += 1;
            }
            let observations: Vec<_> = leaves.iter().map(|leaf| leaf.observation.clone()).collect();
            if !leaves.is_empty() {
                self.inference_batch_histogram[leaves.len()] += 1;
                let mut seen = HashSet::new();
                self.duplicate_leaf_inferences += leaves
                    .iter()
                    .filter_map(|leaf| leaf.key.as_ref())
                    .filter(|key| !seen.insert(*key))
                    .count() as u64;
            }
            let predictions =
                <Self as crate::environment::PolicyValue<E>>::evaluate_batch(self, &observations);
            assert_eq!(predictions.len(), leaves.len());
            let mut wave_expansion_values = HashMap::new();
            for (leaf, prediction) in leaves.iter().zip(&predictions) {
                let values = Self::finish_batch_leaf::<E>(
                    leaf,
                    prediction,
                    nodes,
                    index,
                    &mut wave_expansion_values,
                    self.uniform_prior,
                );
                for &(node_index, edge_index, seat) in leaf.path.iter().rev() {
                    let node = &mut nodes[node_index];
                    if self.dynamic_fpu {
                        node.value = (f64::from(node.visits + 1) * node.value + values[seat])
                            / f64::from(node.visits + 2);
                    }
                    node.visits += 1;
                    node.edges[edge_index].visits += 1;
                    node.edges[edge_index].sum += values[seat];
                }
            }
            completed += wave;
        }
        debug_assert!(root < nodes.len());
    }
    /// Run the same PUCT kernel in an explicit non-canonical environment.
    /// The caller supplies only a public observation and its legal action set.
    pub fn select_environment<E: crate::environment::Environment>(
        &mut self,
        o: &E::Observation,
        legal: &[E::Action],
    ) -> E::Action
    where
        Self: crate::environment::PolicyValue<E>,
        E::Key: Clone,
    {
        assert!(!legal.is_empty());
        if legal.len() == 1 {
            return legal[0];
        }
        let choices = <Self as crate::environment::PolicyValue<E>>::choices(o, legal);
        let mut nodes =
            vec![self.expand_root_environment::<E>(o, choices.as_deref().unwrap_or(legal))];
        let mut index =
            HashMap::from([((E::key(o, self.transferred), self.history_hash()), 0usize)]);
        let worlds: Vec<_> = (0..self.world_pool)
            .map(|_| E::determinize(o, &mut self.rng))
            .collect();
        if self.gumbel {
            let selected = self.gumbel_root::<E>(o, 0, &mut nodes, &mut index, &worlds);
            return nodes[0].edges[selected].action;
        }
        let batch_search = self.inference_batch_size > 1;
        #[cfg(test)]
        let batch_search = batch_search || self.force_batch_search;
        if batch_search {
            if self.inference_batch_size > 1 {
                assert!(
                    self.external_model
                        .is_some_and(|model| !model.uses_history_bridge()),
                    "batched PUCT currently requires a frozen no-history external model"
                );
                assert!(
                    !self.root_only && self.rollout_depth == 0,
                    "batched PUCT does not support root_only or rollout_depth"
                );
            }
            self.select_environment_batched::<E>(o, 0, &mut nodes, &mut index, &worlds);
            return nodes[0]
                .edges
                .iter()
                .max_by(|a, b| {
                    a.visits
                        .cmp(&b.visits)
                        .then_with(|| a.prior.total_cmp(&b.prior))
                })
                .unwrap()
                .action;
        }
        let chance_seeds = if self.config.iterations == 0 {
            Vec::new()
        } else {
            self.make_chance_seeds()
        };
        for simulation in 0..self.config.iterations {
            if simulation > 0
                && self
                    .deadline_ms
                    .zip(self.clock)
                    .is_some_and(|(deadline, clock)| clock() >= deadline)
            {
                break;
            }
            let mut state = if worlds.is_empty() {
                E::determinize(o, &mut self.rng)
            } else {
                worlds[simulation as usize % worlds.len()].clone()
            };
            self.simulate_environment::<E>(
                &mut state,
                self.config.depth.max(1),
                &mut nodes,
                &mut index,
                Self::chance_seed_for(&chance_seeds, simulation as usize),
                None,
            );
            self.simulations += 1;
        }
        nodes[0]
            .edges
            .iter()
            .max_by(|a, b| {
                a.visits
                    .cmp(&b.visits)
                    .then_with(|| a.prior.total_cmp(&b.prior))
            })
            .unwrap()
            .action
    }
}
fn native_public_context(o: &crate::native_environment::Observation) -> [f32; 7] {
    let opponent = 1 - usize::from(o.current);
    let mut context = [0.0; 7];
    for slot in 0..usize::from(o.players[opponent].reserved_count) {
        let reservation = o.players[opponent].reserved[slot];
        context[slot] = f32::from(!reservation.public);
        context[slot + 3] = f32::from(reservation.tier + 1) / 3.0;
        context[6] += context[slot] / 3.0;
    }
    context
}

pub(super) fn key(o: &Observation) -> [u8; 192] {
    debug_assert_eq!(o.phase, Phase::Main);
    let mut bytes = [0u8; 192];
    let mut offset = 0;
    let mut put = |part: &[u8]| {
        bytes[offset..offset + part.len()].copy_from_slice(part);
        offset += part.len();
    };
    for p in &o.players {
        put(&p.tokens);
        put(&p.bonuses);
        put(&[p.score]);
        put(&p.owned.to_le_bytes());
        put(&p.nobles.to_le_bytes());
        for r in &p.reserved {
            put(&[r.card, r.tier, u8::from(r.public)]);
        }
    }
    put(&o.reserved_counts);
    put(&[o.count, o.viewer, o.current, u8::from(o.final_round)]);
    put(&o.bank);
    put(&o.market);
    put(&o.remaining);
    put(&o.nobles.to_le_bytes());
    debug_assert_eq!(offset, 187);
    bytes
}

impl Agent for NeuralAgent {
    fn set_inference_batch_size(&mut self, size: usize) {
        assert!(matches!(size, 1 | 2 | 8));
        self.inference_batch_size = size;
    }
    fn set_search_deadline(&mut self, deadline_ms: Option<f64>) {
        self.deadline_ms = deadline_ms;
    }

    fn wants_public_history(&self) -> bool {
        self.external_model.is_some_and(|m| m.uses_history_bridge())
    }
    fn observe_public_action(&mut self, before: &Observation, action: Action, after: &Observation) {
        let event = if self
            .external_model
            .is_some_and(|m| m.uses_full_public_history())
        {
            crate::public_history::canonical_v2(before, action, after)
        } else {
            crate::public_history::canonical(before, action, after)
        };
        self.observe_event(event);
    }
    fn policy_target(&self) -> Option<[f32; ACTIONS]> {
        self.root_policy
    }
    fn value_target(&self) -> Option<f32> {
        self.root_value
    }
    fn work_counts(&self) -> (u64, u64) {
        (self.simulations, self.calls)
    }
    fn select_action(&mut self, o: &Observation, legal: &[Action]) -> Action {
        self.root_policy = None;
        self.root_value = None;
        self.search_targets = None;self.prior_value=None;
        self.root_challenger_probed = false;
        if o.count != 2
            || o.phase != Phase::Main
            || legal.len() == 1
            || o.turns == u32::MAX
            || (self.transferred && o.turns >= 124)
        {
            let safe = safe_choices(o, legal);
            return best(o, safe.as_deref().unwrap_or(legal), true);
        }
        let mut normalized = o.clone();
        normalized.turns = 0;
        let repeated = self.history.contains(&normalized);
        if self.history.len() == 16 {
            self.history.pop_front();
        }
        self.history.push_back(normalized);
        let safe = safe_choices(o, legal);
        let mut choices = safe.unwrap_or_else(|| legal.to_vec());
        if repeated {
            let buys: Vec<_> = choices
                .iter()
                .copied()
                .filter(|a| matches!(a, Action::BuyVisible(_) | Action::BuyReserved(_)))
                .collect();
            if !buys.is_empty() {
                choices = buys;
            }
        }
        let (mut nodes, mut index) = if self.persistent && self.cached_nodes.len() <= 32_768 {
            (
                std::mem::take(&mut self.cached_nodes),
                std::mem::take(&mut self.cached_index),
            )
        } else {
            self.cached_nodes.clear();
            self.cached_index.clear();
            (Vec::new(), HashMap::new())
        };
        let root = if let Some(&root) = index.get(&self.tree_key(o)) {
            // The real history can add a purchase-only cycle escape. Cached
            // edges must obey the current legal root restrictions as well.
            nodes[root]
                .edges
                .retain(|edge| choices.contains(&edge.action));
            nodes[root].visits = nodes[root].edges.iter().map(|edge| edge.visits).sum();
            if nodes[root].edges.is_empty() {
                nodes[root] =
                    self.expand_root_environment::<crate::environment::Canonical>(o, &choices);
            }
            root
        } else {
            let root = nodes.len();
            nodes.push(self.expand_root_environment::<crate::environment::Canonical>(o, &choices));
            index.insert(self.tree_key(o), root);
            root
        };
        #[cfg(not(target_arch = "wasm32"))]
        let start = std::time::Instant::now();
        let worlds: Vec<_> = (0..self.world_pool)
            .map(|_| o.determinize(&mut self.rng).expect("valid observation"))
            .collect();
        let mut sequence=Vec::with_capacity(384);
        let gumbel_selected = if self.gumbel {
            Some(self.gumbel_root::<crate::environment::Canonical>(
                o, root, &mut nodes, &mut index, &worlds,
            ))
        } else {
            None
        };
        if !self.gumbel && self.inference_batch_size > 1 {
            let chance_universes = self.chance_universes;
            self.chance_universes = 0;
            self.select_environment_batched::<crate::environment::Canonical>(
                o, root, &mut nodes, &mut index, &worlds,
            );
            self.chance_universes = chance_universes;
        } else if !self.gumbel {
            let trained=self.gate_profile>0 && self.config.iterations>0;
            let budget=if trained{
                self.available=(self.available+self.config.iterations).min(720);
                self.available.min(384)
            }else{self.config.iterations};
            let mut used=0;
            for simulation in 0..budget {
                if trained {
                    if let Some(stage)=[0,8,16,32,64,128,192,256,320].iter().position(|&x|x==simulation){
                        let node=&nodes[root];
                        let cost=cost_probability(node,o,stage.min(4));
                        let limit=[0.0009102913491725922, 0.0027308740475177765, 0.005158317645311356, 0.008496052592277528, 0.012744078888416293, 0.016, 0.025, 0.037, 0.049][stage];
                        if stage<5 {
                            if cost<limit { break; }
                        } else {
                            let confidence=change_probability(node,o,4);
                            let share=node.edges.iter().map(|x|x.visits).max().unwrap() as f64/f64::from(node.visits);
                            // Extend if the top choice has little support, or the training traces predict
                            // large discrepancies. Do not spend late credit on already decided positions.
                            let undecided=(0.60-share).max(0.0);
                            let urgency=if o.turns>=40 && (node.value-0.5).abs()<0.25 {1.30}else{1.0};
                            if (cost+0.08*undecided+0.04*confidence)*urgency<limit {break;}
                        }
                    }
                    used+=1;
                }
                #[cfg(target_arch = "wasm32")]
                let time_budget_exhausted = false;
                #[cfg(not(target_arch = "wasm32"))]
                let time_budget_exhausted = self
                    .config
                    .time_budget
                    .is_some_and(|t| start.elapsed() >= t);
                let deadline_exhausted = self
                    .deadline_ms
                    .zip(self.clock)
                    .is_some_and(|(deadline, clock)| clock() >= deadline);
                if simulation > 0 && (time_budget_exhausted || deadline_exhausted) {
                    break;
                }
                let mut wi=simulation as usize;
                let mut preferred=None;
                if trained {
                    let edge=matched_edge(&nodes[root],self.cpuct,self.fpu_reduction);
                    wi=edge.visits as usize;
                    preferred=Some(edge.action);
                    sequence.push(edge.action);
                }
                let mut state=if worlds.is_empty(){
                    o.determinize(&mut self.rng).expect("valid observation")
                }else{worlds[wi%worlds.len()].clone()};
                let forced_action = if let Some(a)=preferred{Some(a)}else if simulation == 1 && !self.persistent {
                    self.root_challenger_ratio
                        .and_then(|ratio| nodes[root].challenger(ratio))
                        .map(|edge| edge.action)
                } else {
                    None
                };
                self.root_challenger_probed |= !trained && forced_action.is_some();
                self.simulate_environment::<crate::environment::Canonical>(
                    &mut state,
                    self.config.depth.max(1),
                    &mut nodes,
                    &mut index,
                    None,
                    forced_action,
                );
                self.simulations += 1;
            }
            if trained{
                self.available-=used;
                let bucket=[0,8,16,32,64,128,192,256,320,384].iter().position(|&k|k==used).unwrap_or(10);
                self.buckets[bucket]+=1;
            }
        }
        let selected = if let Some(i) = gumbel_selected {
            &nodes[root].edges[i]
        } else {
            nodes[root]
                .edges
                .iter()
                .max_by(|a, b| {
                    a.visits
                        .cmp(&b.visits)
                        .then_with(|| a.prior.total_cmp(&b.prior))
                })
                .unwrap()
        };
        let selected=reconsider(&nodes[root],selected,&sequence,o.turns);
        let mut selected=selected;
        if self.gate_profile==41 && let Some(winning)=super::proof::forced_choice(o,legal,selected.action){
            let mut prior:Vec<_>=winning.iter().map(|&a|nodes[root].edges.iter().find(|e|e.action==a).map_or(1e-7,|e|e.prior.max(1e-7))).collect();
            super::tide::shape(o,&winning,&mut prior,nodes[root].value,20,true);
            if let Some((i,_))=prior.iter().enumerate().max_by(|a,b|a.1.total_cmp(b.1))
                && let Some(new)=nodes[root].edges.iter().find(|e|e.action==winning[i]){
                    selected=new;
                    self.forced_count+=1;
            }
        }
        let visits: u32 = nodes[root].edges.iter().map(|e| e.visits).sum();
        self.prior_value=Some(nodes[root].value);if self.capture_search_targets && visits > 0 {
            let mut targets = SearchTargets {
                visits: [0; ACTIONS],
                q: [None; ACTIONS],
                root_value: (nodes[root].edges.iter().map(|e| e.sum).sum::<f64>()
                    / f64::from(visits)) as f32,
                network_value: nodes[root].value as f32,
            };
            for edge in &nodes[root].edges {
                let i = action_index(edge.action).expect("Main action");
                targets.visits[i] = edge.visits;
                if edge.visits > 0 {
                    targets.q[i] = Some((edge.sum / f64::from(edge.visits)) as f32);
                }
            }
            self.search_targets = Some(targets);
        }
        if visits > 0 {
            let mut policy = [0.0; ACTIONS];
            let improved = if self.gumbel {
                Some(nodes[root].improved_policy(self.gumbel_cvisit, self.gumbel_cscale))
            } else {
                None
            };
            for (i, edge) in nodes[root].edges.iter().enumerate() {
                policy[action_index(edge.action).unwrap()] = improved
                    .as_ref()
                    .map_or(edge.visits as f32 / visits as f32, |p| p[i] as f32);
            }
            self.root_policy = Some(policy);
            self.root_value = Some(if selected.visits==0{1.0}else{(selected.sum / f64::from(selected.visits)) as f32});
        }
        let action = selected.action;
        if self.persistent {
            self.cached_nodes = nodes;
            self.cached_index = index;
        }
        action
    }
}

pub fn value(o: &Observation) -> f64 {
    let (_, v) = model().infer(&features(o));
    1.0 / (1.0 + f64::from(-v.clamp(-30.0, 30.0)).exp())
}

#[cfg(not(all(feature = "external-model-only", target_arch = "wasm32")))]
fn model_v2() -> &'static Model {
    static MODEL: OnceLock<Model> = OnceLock::new();
    MODEL.get_or_init(|| Model::from_bytes(include_bytes!("models/e26.bin")))
}
#[cfg(all(feature = "external-model-only", target_arch = "wasm32"))]
fn model_v2() -> &'static Model {
    panic!("embedded neural checkpoints are disabled in this build")
}
pub fn value_v2(o: &Observation) -> f64 {
    let (_, v) = model_v2().infer(&super::neural::enhanced_features(o));
    1.0 / (1.0 + f64::from(-v.clamp(-30.0, 30.0)).exp())
}

#[cfg(not(all(feature = "external-model-only", target_arch = "wasm32")))]
fn model_transferred() -> &'static super::transfer::Model {
    static MODEL: OnceLock<super::transfer::Model> = OnceLock::new();
    MODEL.get_or_init(|| super::transfer::Model::from_bytes(include_bytes!("models/e30.bin")))
}
#[cfg(all(feature = "external-model-only", target_arch = "wasm32"))]
fn model_transferred() -> &'static super::transfer::Model {
    panic!("embedded neural checkpoints are disabled in this build")
}

#[cfg(not(all(feature = "external-model-only", target_arch = "wasm32")))]
fn model_self_play() -> &'static Model {
    static MODEL: OnceLock<Model> = OnceLock::new();
    MODEL.get_or_init(|| Model::from_bytes(include_bytes!("models/e28.bin")))
}
#[cfg(all(feature = "external-model-only", target_arch = "wasm32"))]
fn model_self_play() -> &'static Model {
    panic!("embedded neural checkpoints are disabled in this build")
}

#[cfg(not(all(feature = "external-model-only", target_arch = "wasm32")))]
fn model_expert() -> &'static Model {
    static MODEL: OnceLock<Model> = OnceLock::new();
    MODEL.get_or_init(|| Model::from_bytes(include_bytes!("models/e27.bin")))
}
#[cfg(all(feature = "external-model-only", target_arch = "wasm32"))]
fn model_expert() -> &'static Model {
    panic!("embedded neural checkpoints are disabled in this build")
}
pub fn value_expert(o: &Observation) -> f64 {
    let (_, v) = model_expert().infer(&super::neural::enhanced_features(o));
    1.0 / (1.0 + f64::from(-v.clamp(-30.0, 30.0)).exp())
}

/// Immutable checkpoint handles are cached once per process, outside search.
/// The loop records file hashes and does not replace a running process's model.
pub fn flywheel_model(candidate: bool) -> &'static super::transfer::Model {
    static BEST: OnceLock<super::transfer::Model> = OnceLock::new();
    static CANDIDATE: OnceLock<super::transfer::Model> = OnceLock::new();
    let (cache, variable) = if candidate {
        (&CANDIDATE, "SPLENDOR_CANDIDATE_MODEL")
    } else {
        (&BEST, "SPLENDOR_BEST_MODEL")
    };
    cache.get_or_init(|| {
        let path = std::env::var(variable).expect("flywheel checkpoint path is required");
        let bytes = std::fs::read(path).expect("read flywheel checkpoint");
        super::transfer::Model::from_bytes(&bytes)
    })
}

impl crate::environment::PolicyValue<crate::environment::Canonical> for NeuralAgent {
    type Policy = [f32; 67];
    fn evaluate(&mut self, o: &Observation) -> (Self::Policy, f64) {
        self.leaf(o)
    }
    fn evaluate_batch(&mut self, observations: &[Observation]) -> Vec<(Self::Policy, f64)> {
        self.canonical_leaf_batch(observations)
    }
    fn solved(&self,o:&Observation,legal:&[Action])->Option<f64>{
        if self.gate_profile>0 {super::proof::resolved(o,legal)}else{None}
    }
    fn restricted(&self,o:&Observation,legal:&[Action])->Option<Vec<Action>>{
        if self.gate_profile>0 && o.current==0 && o.players[1].score>=7 {
            if let Some(super::proof::Decision::Block(actions))=super::proof::restrict(o,legal){
                return Some(actions.to_vec());
            }
        }
        safe_choices(o,legal)
    }
    fn choices(o: &Observation, legal: &[Action]) -> Option<Vec<Action>> {
        safe_choices(o, legal)
    }
    fn rollout_action(&mut self, o: &Observation, legal: &[Action]) -> Action {
        best(o, legal, true)
    }
}
impl crate::environment::PolicyValue<crate::environment::AlphaZeroNative> for NeuralAgent {
    type Policy = [f32; 81];
    fn evaluate(&mut self, o: &crate::native_environment::Observation) -> (Self::Policy, f64) {
        self.native_leaf(o)
    }
    fn evaluate_batch(
        &mut self,
        observations: &[crate::native_environment::Observation],
    ) -> Vec<(Self::Policy, f64)> {
        self.native_leaf_batch(observations)
    }
    fn choices(_: &crate::native_environment::Observation, _: &[u8]) -> Option<Vec<u8>> {
        None
    }
    fn rollout_action(&mut self, o: &crate::native_environment::Observation, legal: &[u8]) -> u8 {
        let (policy, _) = self.native_leaf(o);
        legal
            .iter()
            .copied()
            .max_by(|&a, &b| policy[a as usize].total_cmp(&policy[b as usize]))
            .unwrap()
    }
}

#[cfg(feature = "information-benchmark")]
impl crate::environment::PolicyValue<crate::privileged_environment::PrivilegedNative>
    for NeuralAgent
{
    type Policy = [f32; 81];
    fn evaluate(&mut self, o: &crate::privileged_environment::Observation) -> (Self::Policy, f64) {
        self.native_world_leaf(
            &o.observation,
            &o.state().expect("validated privileged partition"),
        )
    }
    fn choices(_: &crate::privileged_environment::Observation, _: &[u8]) -> Option<Vec<u8>> {
        None
    }
    fn rollout_action(
        &mut self,
        o: &crate::privileged_environment::Observation,
        legal: &[u8],
    ) -> u8 {
        let (policy, _) = <Self as crate::environment::PolicyValue<
            crate::privileged_environment::PrivilegedNative,
        >>::evaluate(self, o);
        legal
            .iter()
            .copied()
            .max_by(|&a, &b| policy[a as usize].total_cmp(&policy[b as usize]))
            .unwrap()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::environment::Environment;
    #[test]
    fn runtime_deadline_stops_search_and_can_be_cleared() {
        let state = GameState::new(2, 91337).unwrap();
        let o = state.observe(0);
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        for gumbel in [false, true] {
            let config = SearchConfig {
                iterations: 32,
                depth: 4,
                ..Default::default()
            };
            let mut agent = NeuralAgent::new(77, config);
            agent.gumbel = gumbel;
            agent.clock = Some(|| 10.0);
            agent.set_search_deadline(Some(9.0));
            assert!(legal.contains(&agent.select_action(&o, &legal)));
            assert_eq!(agent.work_counts().0, 1);
            agent.set_search_deadline(None);
            assert!(legal.contains(&agent.select_action(&o, &legal)));
            assert_eq!(agent.work_counts().0, 33);
        }
    }

    #[test]
    fn chance_universe_seeds_are_policy_rng_derived_and_zero_preserves_rng() {
        let mut disabled = NeuralAgent::new(818, SearchConfig::default());
        let mut control = NeuralAgent::new(818, SearchConfig::default());
        assert!(disabled.make_chance_seeds().is_empty());
        assert_eq!(disabled.rng.next_u64(), control.rng.next_u64());

        let mut first = NeuralAgent::new(818, SearchConfig::default());
        let mut second = NeuralAgent::new(818, SearchConfig::default());
        first.chance_universes = 3;
        second.chance_universes = 3;
        let seeds = first.make_chance_seeds();
        assert_eq!(seeds, second.make_chance_seeds());
        assert_eq!(seeds.len(), 3);
        assert!(seeds.iter().all(|seed| *seed != 0));
    }

    #[test]
    fn diagnostic_targets_preserve_search_and_mask_unvisited_edges() {
        let state = GameState::new(2, 42).unwrap();
        let o = state.observe(0);
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        for gumbel in [false, true] {
            let config = SearchConfig {
                iterations: 32,
                depth: 4,
                ..Default::default()
            };
            let mut original = NeuralAgent::new(77, config.clone());
            let mut captured = NeuralAgent::new(77, config);
            original.gumbel = gumbel;
            captured.gumbel = gumbel;
            captured.capture_search_targets = true;
            assert_eq!(
                original.select_action(&o, &legal),
                captured.select_action(&o, &legal)
            );
            assert_eq!(original.work_counts(), captured.work_counts());
            assert_eq!(original.policy_target(), captured.policy_target());
            assert_eq!(original.value_target(), captured.value_target());
            let t = captured.search_targets.as_ref().unwrap();
            let count: u32 = t.visits.iter().sum();
            assert_eq!(count, 32);
            let mut sum = 0.0f64;
            for i in 0..ACTIONS {
                assert_eq!(t.q[i].is_some(), t.visits[i] > 0);
                if let Some(q) = t.q[i] {
                    assert!((0.0..=1.0).contains(&q));
                    assert!(legal.iter().any(|&a| action_index(a) == Some(i)));
                    sum += f64::from(q) * f64::from(t.visits[i]);
                }
            }
            assert!((sum / f64::from(count) - f64::from(t.root_value)).abs() < 1e-6);
            assert!((0.0..=1.0).contains(&t.network_value));
            captured.select_action(&o, &legal[..1]);
            assert!(captured.search_targets.is_none());
        }
    }

    #[test]
    fn forced_batch_size_one_matches_sequential_environment_search() {
        let state = GameState::new(2, 77123).unwrap();
        let observation = state.observe(0);
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        let config = SearchConfig {
            iterations: 24,
            depth: 8,
            ..Default::default()
        };
        let mut scalar = NeuralAgent::new(902, config.clone());
        let mut queued = NeuralAgent::new(902, config);
        queued.force_batch_search = true;
        scalar.world_pool = 3;
        queued.world_pool = 3;
        scalar.chance_universes = 3;
        queued.chance_universes = 3;
        let expected =
            scalar.select_environment::<crate::environment::Canonical>(&observation, &legal);
        let actual =
            queued.select_environment::<crate::environment::Canonical>(&observation, &legal);
        assert_eq!(actual, expected);
        assert_eq!(queued.work_counts(), scalar.work_counts());
        assert_eq!(queued.rng.next_u64(), scalar.rng.next_u64());
    }

    #[test]
    fn expired_batch_deadline_finishes_one_wave() {
        let state = GameState::new(2, 77125).unwrap();
        let observation = state.observe(0);
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        let mut agent = NeuralAgent::new(
            904,
            SearchConfig {
                iterations: 17,
                depth: 8,
                ..Default::default()
            },
        );
        agent.clock = Some(|| 100.0);
        agent.set_search_deadline(Some(99.0));
        let root =
            agent.expand_root_environment::<crate::environment::Canonical>(&observation, &legal);
        let mut nodes = vec![root];
        let mut index = HashMap::from([(
            (
                crate::environment::Canonical::key(&observation, false),
                agent.history_hash(),
            ),
            0usize,
        )]);
        agent.inference_batch_size = 8;
        agent.select_environment_batched::<crate::environment::Canonical>(
            &observation,
            0,
            &mut nodes,
            &mut index,
            &[],
        );
        assert_eq!(agent.simulations, 8);
        assert_eq!(nodes[0].visits, 8);
        let mut scalar = NeuralAgent::new(
            904,
            SearchConfig {
                iterations: 17,
                depth: 8,
                ..Default::default()
            },
        );
        scalar.clock = Some(|| 100.0);
        scalar.set_search_deadline(Some(99.0));
        let action =
            scalar.select_environment::<crate::environment::Canonical>(&observation, &legal);
        assert!(legal.contains(&action));
        assert_eq!(scalar.simulations, 1);
    }

    #[test]
    fn batched_leaf_waves_consume_exact_simulation_budget() {
        let state = GameState::new(2, 77124).unwrap();
        let observation = state.observe(0);
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        let mut agent = NeuralAgent::new(
            903,
            SearchConfig {
                iterations: 17,
                depth: 8,
                ..Default::default()
            },
        );
        let root =
            agent.expand_root_environment::<crate::environment::Canonical>(&observation, &legal);
        let mut nodes = vec![root];
        let mut index = HashMap::from([(
            (
                crate::environment::Canonical::key(&observation, false),
                agent.history_hash(),
            ),
            0usize,
        )]);
        let worlds: Vec<_> = (0..3)
            .map(|_| crate::environment::Canonical::determinize(&observation, &mut agent.rng))
            .collect();
        agent.world_pool = 3;
        agent.chance_universes = 3;
        agent.inference_batch_size = 8;
        agent.select_environment_batched::<crate::environment::Canonical>(
            &observation,
            0,
            &mut nodes,
            &mut index,
            &worlds,
        );
        assert_eq!(agent.simulations, 17);
        assert_eq!(nodes[0].visits, 17);
        assert_eq!(
            nodes[0].edges.iter().map(|edge| edge.visits).sum::<u32>(),
            17
        );
    }

    #[test]
    fn duplicate_unexpanded_leaves_reuse_first_wave_value() {
        let state = GameState::new(2, 77125).unwrap();
        let observation = state.observe(0);
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        let key = (crate::environment::Canonical::key(&observation, false), 0);
        let leaf = PendingLeaf {
            observation,
            legal: Some(legal.iter().copied().collect()),
            key: Some(key),
            seat: 0,
            path: Vec::new(),
        };
        let mut nodes = Vec::new();
        let mut index = HashMap::new();
        let mut frozen = HashMap::new();
        let policy = [0.0; ACTIONS];
        let first = NeuralAgent::finish_batch_leaf::<crate::environment::Canonical>(
            &leaf,
            &(policy, 0.2),
            &mut nodes,
            &mut index,
            &mut frozen,
            0.0,
        );
        let second = NeuralAgent::finish_batch_leaf::<crate::environment::Canonical>(
            &leaf,
            &(policy, 0.8),
            &mut nodes,
            &mut index,
            &mut frozen,
            0.0,
        );
        assert_eq!(nodes.len(), 1);
        assert_eq!(first, second);
        assert_eq!(nodes[0].value, 0.2);
    }
    use splendor_core::{ActionSet, GameState};
    #[test]
    fn completed_q_policy_and_mixed_value() {
        let mut node = Node {
            edges: vec![
                Edge {
                    action: Action::BuyVisible(0),
                    prior: 0.6,
                    visits: 2,
                    sum: 1.6,
                },
                Edge {
                    action: Action::BuyVisible(1),
                    prior: 0.3,
                    visits: 1,
                    sum: 0.2,
                },
                Edge {
                    action: Action::BuyVisible(2),
                    prior: 0.1,
                    visits: 0,
                    sum: 0.0,
                },
            ],
            visits: 3,
            value: 0.4,
        };
        let weighted = (0.6 * 0.8 + 0.3 * 0.2) / 0.9;
        assert!((node.mixed_value() - (0.4 + 3.0 * weighted) / 4.0).abs() < 1e-12);
        let p = node.improved_policy(50.0, 0.1);
        assert!((p[..3].iter().sum::<f64>() - 1.0).abs() < 1e-12);
        assert!(p[2] > 0.0 && p[0] > p[1]);
        for e in &mut node.edges {
            e.visits = 1;
            e.sum = 0.5;
        }
        let p = node.improved_policy(50.0, 0.1);
        for (i, e) in node.edges.iter().enumerate() {
            assert!((p[i] - e.prior).abs() < 1e-12);
        }
        node.edges[0].sum = 0.9;
        node.edges[1].sum = 0.1;
        node.edges[2].sum = 0.4;
        let p = node.improved_policy(50.0, 0.1);
        let original: f64 = node.edges.iter().map(|e| e.prior * e.sum).sum();
        let improved: f64 = node
            .edges
            .iter()
            .enumerate()
            .map(|(i, e)| p[i] * e.sum)
            .sum();
        assert!(improved >= original);
    }
    #[test]
    fn gumbel_exact_budget_legal_targets_and_seed_identity() {
        for budget in [0, 1, 2, 3, 7, 8, 16, 128] {
            let state = GameState::new(2, 4290000000).unwrap();
            let mut legal = ActionSet::new();
            state.legal_actions(&mut legal);
            let o = state.observe(0);
            let config = SearchConfig {
                iterations: budget,
                depth: 4,
                ..Default::default()
            };
            let mut agents = std::array::from_fn::<_, 2, _>(|_| {
                let mut a = NeuralAgent::new(72, config.clone());
                a.transferred = true;
                a.gumbel = true;
                a.gumbel_noise = 1.0;
                a.world_pool = 3;
                a.uniform_prior = 0.0;
                a
            });
            let actions = agents.each_mut().map(|a| a.select_action(&o, &legal));
            assert_eq!(actions[0], actions[1]);
            assert!(legal.contains(&actions[0]));
            assert_eq!(agents[0].simulations, u64::from(budget));
            assert_eq!(agents[0].root_policy, agents[1].root_policy);
            if budget > 0 {
                let p = agents[0].root_policy.unwrap();
                assert!(p.iter().all(|v| v.is_finite() && *v >= 0.0));
                assert!((p.iter().sum::<f32>() - 1.0).abs() < 1e-5);
                for (i, v) in p.iter().enumerate() {
                    if *v > 0.0 {
                        assert!(legal.iter().any(|a| action_index(*a) == Some(i)));
                    }
                }
                let v = agents[0].root_value.unwrap();
                assert!(v.is_finite() && (0.0..=1.0).contains(&v));
            }
        }
    }
    #[test]
    fn correction_runs_once_at_root_and_base_runs_at_leaves() {
        let model = Box::leak(Box::new(super::super::transfer::Model::from_bytes(
            include_bytes!("../../../research/e63/model/model.bin"),
        )));
        let state = GameState::new(2, 4500000000).unwrap();
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        let o = state.observe(0);
        for gumbel in [false, true] {
            for root_only in [false, true] {
                let mut a = NeuralAgent::new(
                    77,
                    SearchConfig {
                        iterations: 16,
                        depth: 4,
                        ..Default::default()
                    },
                );
                a.transferred = true;
                a.external_model = Some(model);
                a.gumbel = gumbel;
                a.root_only = root_only;
                a.world_pool = 3;
                let action = a.select_action(&o, &legal);
                assert!(legal.contains(&action));
                assert_eq!(a.simulations, 16);
                if root_only {
                    assert_eq!(a.correction_calls, 1);
                    assert!(a.calls > 1);
                } else {
                    assert_eq!(a.correction_calls, a.calls);
                    assert!(a.correction_calls > 1);
                }
            }
        }
    }
    #[cfg(feature = "information-benchmark")]
    #[test]
    fn privileged_native_leaf_uses_exact_partition_at_every_actor() {
        use crate::environment::{Environment, PolicyValue};
        use crate::native_environment::{Observation as NativeObservation, Player};
        use crate::privileged_environment::PrivilegedNative;
        let c = GameState::new(2, 96).unwrap().observe(0);
        let ids: Vec<_> = (0..10).filter(|id| c.nobles & (1 << id) != 0).collect();
        let native = NativeObservation {
            viewer: 0,
            current: 0,
            turns: 0,
            bank: c.bank,
            market: c.market,
            remaining: c.remaining,
            noble_ids: [ids[2], ids[0], ids[1]],
            nobles: 7,
            players: [Player::default(), Player::default()],
        };
        let model = Box::leak(Box::new(crate::transfer::Model::from_bytes(
            include_bytes!("../../../research/e81/model/model.bin"),
        )));
        let mut world = native.determinize(&mut Rng::new(123)).unwrap();
        let mut agent = NeuralAgent::new(987, SearchConfig::default());
        agent.external_model = Some(model);
        // Both actors have blind reservations; simulated chance changes the
        // partition. Every evaluation must use exactly that simulated state.
        for action in [24, 25, 80, 80] {
            world.apply(action, &mut Rng::new(456), None).unwrap();
            let o = PrivilegedNative::observe(&world, world.current_player());
            assert_eq!(
                PrivilegedNative::determinize(&o, &mut Rng::new(1)).features(),
                world.features()
            );
            assert_eq!(
                PrivilegedNative::determinize(&o, &mut Rng::new(2)).features(),
                world.features()
            );
            let (p, v) = model.infer(&world.model_features());
            let expected = (p, (f64::from(v[0]) + 1.0) / 2.0);
            assert_eq!(
                <NeuralAgent as PolicyValue<PrivilegedNative>>::evaluate(&mut agent, &o),
                expected
            );
            assert_eq!(agent.native_world_leaf(&o.observation, &world), expected);
        }
    }
    #[test]
    fn public_native_leaf_preserves_teacher_noble_order() {
        use crate::native_environment::{Observation as NativeObservation, Player};
        let original = include_bytes!("../../../research/e81/model/model.bin");
        let mut bytes = b"SPPUB751".to_vec();
        bytes.extend(1u32.to_le_bytes());
        for row in original[..56 * 56 * 4].as_chunks::<{ 56 * 4 }>().0 {
            bytes.extend(row);
            bytes.extend([0; 19 * 4]);
        }
        bytes.extend(&original[56 * 56 * 4..]);
        let model = Box::leak(Box::new(crate::transfer::Model::from_bytes(&bytes)));
        assert!(model.uses_native_noble_order());
        let canonical = GameState::new(2, 95).unwrap().observe(0);
        let ids: Vec<_> = (0..10)
            .filter(|id| canonical.nobles & (1 << id) != 0)
            .collect();
        let native = NativeObservation {
            viewer: 0,
            current: 0,
            turns: 0,
            bank: canonical.bank,
            market: canonical.market,
            remaining: canonical.remaining,
            noble_ids: [ids[2], ids[0], ids[1]],
            nobles: 7,
            players: [Player::default(), Player::default()],
        };
        let world = native.determinize(&mut Rng::new(99)).unwrap();
        assert_ne!(world.features(), world.model_features());
        let (policy, value) = model.infer_with_profile(&world.features(), &[0.0; 7], true);
        let mut agent = NeuralAgent::new(99, SearchConfig::default());
        agent.external_model = Some(model);
        assert_eq!(
            agent.native_leaf(&native),
            (policy, (f64::from(value[0]) + 1.0) / 2.0)
        );
        let mut canonical_agent = NeuralAgent::new(
            99,
            SearchConfig {
                iterations: 16,
                depth: 4,
                ..Default::default()
            },
        );
        canonical_agent.transferred = true;
        canonical_agent.external_model = Some(model);
        canonical_agent.gumbel = true;
        canonical_agent.world_pool = 3;
        let state = GameState::new(2, 95).unwrap();
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        assert!(legal.contains(&canonical_agent.select_action(&canonical, &legal)));
        assert_eq!(canonical_agent.simulations, 16);
        assert!(canonical_agent.calls > 1);
    }
    #[test]
    fn learned_public_models_use_only_root_correction() {
        for bytes in [
            include_bytes!("../../../research/e86/initial/model.bin").as_slice(),
            include_bytes!("../../../research/e88/initial/probe.bin").as_slice(),
        ] {
            let model = Box::leak(Box::new(super::super::transfer::Model::from_bytes(bytes)));
            let base = super::super::transfer::Model::from_bytes(include_bytes!(
                "../../../research/e81/model/model.bin"
            ));
            let mut state = GameState::new(2, 4670000000).unwrap();
            state
                .apply_action(splendor_core::Action::ReserveDeck(0))
                .unwrap();
            let mut legal = ActionSet::new();
            state.legal_actions(&mut legal);
            let o = state.observe(state.current_player());
            let context = super::super::transfer::public_context(&o);
            assert!(context[6] > 0.0);
            let mut expected = None;
            for sample in 0..8 {
                let x = super::super::transfer::encode(&o, &mut Rng::new(sample));
                assert_eq!(model.infer_base(&x), base.infer(&x));
                let prediction = model.infer_with_context(&x, &context);
                if let Some(old) = expected {
                    assert_eq!(prediction, old);
                }
                expected = Some(prediction);
            }
            let mut a = NeuralAgent::new(
                86,
                SearchConfig {
                    iterations: 16,
                    depth: 4,
                    ..Default::default()
                },
            );
            a.transferred = true;
            a.external_model = Some(model);
            a.gumbel = true;
            a.root_only = true;
            a.world_pool = 3;
            assert!(legal.contains(&a.select_action(&o, &legal)));
            assert_eq!(a.simulations, 16);
            assert_eq!(a.correction_calls, 1);
            assert!(a.calls > 1);
        }
    }
    #[test]
    fn belief_transform_runs_only_at_the_root() {
        let model = Box::leak(Box::new(super::super::transfer::Model::from_bytes(
            include_bytes!("../../../research/e81/model/model.bin"),
        )));
        let state = GameState::new(2, 4630000000).unwrap();
        let mut legal = ActionSet::new();
        state.legal_actions(&mut legal);
        let o = state.observe(0);
        let mut a = NeuralAgent::new(
            85,
            SearchConfig {
                iterations: 16,
                depth: 4,
                ..Default::default()
            },
        );
        a.transferred = true;
        a.external_model = Some(model);
        a.gumbel = true;
        a.belief_root = true;
        a.world_pool = 3;
        assert!(legal.contains(&a.select_action(&o, &legal)));
        assert_eq!(a.simulations, 16);
        assert_eq!(a.belief_calls, 1);
        assert!(a.calls > 1);
    }
    #[test]
    fn transferred_keys_include_the_network_turn_input() {
        let state = GameState::new(2, 620000007).unwrap();
        let o = state.observe(0);
        let mut later = o.clone();
        later.turns = 2;
        let mut agent = NeuralAgent::new(1, SearchConfig::default());
        assert_eq!(agent.tree_key(&o), agent.tree_key(&later));
        agent.transferred = true;
        assert_ne!(agent.tree_key(&o), agent.tree_key(&later));
    }
    #[test]
    fn compact_keys_preserve_exact_observation_identity() {
        let mut seen = HashMap::new();
        let mut rng = Rng::new(771);
        for seed in 0..100 {
            let mut state = GameState::new(2, seed).unwrap();
            let mut legal = ActionSet::new();
            for _ in 0..200 {
                state.legal_actions(&mut legal);
                if legal.is_empty() {
                    break;
                }
                if state.phase() == Phase::Main {
                    let mut o = state.observe(state.current_player());
                    o.turns = 0;
                    if let Some(old) = seen.insert(key(&o), o.clone()) {
                        assert_eq!(old, o);
                    }
                }
                state.apply_action(legal[rng.index(legal.len())]).unwrap();
            }
        }
    }
    #[test]
    fn persistent_tree_is_observation_only_and_keeps_actions_legal() {
        let mut state = GameState::new(2, 380000007).unwrap();
        let config = SearchConfig {
            iterations: 8,
            depth: 8,
            ..Default::default()
        };
        let mut a = NeuralAgent::new(7, config.clone());
        let mut b = NeuralAgent::new(7, config);
        a.persistent = true;
        b.persistent = true;
        a.enhanced = true;
        b.enhanced = true;
        let mut rng = Rng::new(379);
        let mut legal = ActionSet::new();
        for _ in 0..100 {
            state.legal_actions(&mut legal);
            if legal.is_empty() {
                break;
            }
            let observation = state.observe(state.current_player());
            let other = observation
                .determinize(&mut rng)
                .unwrap()
                .observe(state.current_player());
            let action = a.select_action(&observation, &legal);
            assert_eq!(action, b.select_action(&other, &legal));
            assert_eq!(a.policy_target(), b.policy_target());
            assert!(legal.contains(&action));
            if observation.phase == Phase::Main && legal.len() > 1 {
                assert!(!a.cached_nodes.is_empty());
                // Query the same information state again to exercise cache reuse.
                let reused = a.select_action(&observation, &legal);
                assert_eq!(reused, b.select_action(&other, &legal));
                assert!(legal.contains(&reused));
            }
            state.apply_action(action).unwrap();
        }
    }
    #[test]
    fn neural_tree_choices_match_across_hidden_worlds() {
        let mut s = GameState::new(2, 492).unwrap();
        let mut rng = Rng::new(917);
        let mut legal = ActionSet::new();
        for _ in 0..80 {
            s.legal_actions(&mut legal);
            if legal.is_empty() {
                break;
            }
            let o = s.observe(s.current_player());
            let other = o.determinize(&mut rng).unwrap().observe(s.current_player());
            assert_eq!(o, other);
            let config = SearchConfig {
                iterations: 8,
                depth: 8,
                ..Default::default()
            };
            let mut a = NeuralAgent::new(1, config.clone());
            let mut b = NeuralAgent::new(1, config);
            let action = a.select_action(&o, &legal);
            assert_eq!(action, b.select_action(&other, &legal));
            assert_eq!(a.policy_target(), b.policy_target());
            assert_eq!(a.value_target(), b.value_target());
            if let Some(policy) = a.policy_target() {
                assert!((policy.iter().sum::<f32>() - 1.0).abs() < 1e-6);
                for (i, weight) in policy.iter().enumerate() {
                    assert!((0.0..=1.0).contains(weight));
                    if *weight > 0.0 {
                        assert!(legal.iter().any(|&action| action_index(action) == Some(i)));
                    }
                }
                assert!((0.0..=1.0).contains(&a.value_target().unwrap()));
            }
            assert!(legal.contains(&action));
            s.apply_action(legal[rng.index(legal.len())]).unwrap();
        }
    }
}

impl NeuralAgent {pub fn odds_value(&mut self,o:&Observation)->f64{self.leaf(o).1}}

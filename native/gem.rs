use std::{collections::HashMap,ffi::{c_void,c_char,CString,CStr},sync::{Mutex,Arc,LazyLock,OnceLock}};
unsafe extern "C" {
    fn gem_failure()->*const c_char;
    fn start_model(data:*const u8,len:usize)->usize;
    fn predict(session:usize, data:*const f32,out:*mut f32)->i32;
    fn gd_start(proc:*mut c_void,lib:*mut c_void,init:*mut c_void)->u8;
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn gem_init(proc:*mut c_void,lib:*mut c_void,init:*mut c_void)->u8{
    unsafe{gd_start(proc,lib,init)}
}
type Output=Vec<([f32;81],[f32;2])>;
static MODELS: [OnceLock<usize>;2]=[const{OnceLock::new()};2];
fn load(id:usize)->usize{
    static LOAD: Mutex<()>=Mutex::new(());
    *MODELS[id].get_or_init(||{
        let _guard=LOAD.lock().unwrap();
        let data:&[u8]=if id==0{include_bytes!("57f6e227f8ac0382-1.onnx")}else{include_bytes!("c966ace315d2fa2f-1.onnx")};
        unsafe{start_model(data.as_ptr(),data.len())}
    })
}
fn infer<const ID:usize>(x:&[f32],n:usize)->Output{
    assert_eq!(x.len(),n*31*48);
    let session=load(ID);
    assert_ne!(session,0);
    x.chunks_exact(31*48).map(|sample|{
        let mut y=[0f32;83];
        assert_eq!(unsafe{predict(session,sample.as_ptr(),y.as_mut_ptr())},0);
        assert!(y.iter().all(|v|v.is_finite()));
        (y[..81].try_into().unwrap(),[y[81],y[82]])
    }).collect()
}
type Agent=Box<dyn FnMut(&str)->String+Send>;
static AGENTS:LazyLock<Mutex<HashMap<i64,Arc<Mutex<Agent>>>>>=LazyLock::new(Default::default);
fn request(text:&str)->Option<String>{
    let mut parts=text.splitn(4,' ');
    let kind=parts.next()?;
    let id:i64=parts.next()?.parse().ok()?;
    if kind=="close"{AGENTS.lock().ok()?.remove(&id);return Some("{}".to_owned())}
    let seed=parts.next()?.parse::<u64>().ok()?;
    let data=parts.next()?;
    if load(usize::from(kind=="legend"||kind=="forecast"))==0{return Some(format!("{{\"error\":{:?}}}",unsafe{CStr::from_ptr(gem_failure())}.to_string_lossy()))}
    let agent={
        let mut map=AGENTS.lock().ok()?;
        if !map.contains_key(&id){
            let a:Agent=match kind{
                "expert"=>Box::new(expert::session(seed,infer::<0>)),
                "legend"=>Box::new(legend::session(seed,infer::<1>)),
                "odds"=>Box::new(odds::session(seed,infer::<0>)),
                "forecast"=>Box::new(forecast::session(seed,infer::<1>)),
                _=>return None
            };
            map.insert(id,Arc::new(Mutex::new(a)));
        }
        map.get(&id)?.clone()
    };
    Some((agent.lock().ok()?)(data))
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn gem_call(p:*const c_char)->*mut c_char{
    let answer=std::panic::catch_unwind(||request(unsafe{CStr::from_ptr(p)}.to_str().ok()?)).ok().flatten();
    CString::new(answer.unwrap_or_else(||r#"{"error":"native inference"}"#.into())).unwrap().into_raw()
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn gem_free(p:*mut c_char){unsafe{drop(CString::from_raw(p))}}

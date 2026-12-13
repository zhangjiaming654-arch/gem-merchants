use std::cell::RefCell;
use std::io::{self, Read, Write};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

struct Pipe {
    child: Child,
    input: Option<ChildStdin>,
    output: ChildStdout,
}

thread_local! {
    static PIPE: RefCell<Option<Pipe>> = const { RefCell::new(None) };
}

impl Drop for Pipe {
    fn drop(&mut self) {
        self.input.take();
        let _ = self.child.wait();
    }
}

pub fn start(python: &str, script: &str, checkpoint: &str) -> io::Result<()> {
    let mut child = Command::new(python)
        .args([script, checkpoint])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()?;
    let input = child.stdin.take();
    let output = child.stdout.take().expect("piped tensor backend stdout");
    let mut pipe = Pipe { child, input, output };
    let mut magic = [0; 8];
    pipe.output.read_exact(&mut magic)?;
    if &magic != b"SPENTY01" {
        return Err(io::Error::other("invalid Entity backend handshake"));
    }
    PIPE.set(Some(pipe));
    Ok(())
}

pub fn infer(tokens: &[f32], size: usize) -> Vec<([f32; 81], [f32; 2])> {
    PIPE.with_borrow_mut(|pipe| {
        let pipe = pipe.as_mut().expect("started tensor backend");
        let mut request = Vec::with_capacity(4 + tokens.len() * 4);
        request.extend_from_slice(&(size as u32).to_le_bytes());
        request.extend(tokens.iter().flat_map(|value| value.to_le_bytes()));
        let input = pipe.input.as_mut().expect("open tensor backend input");
        input.write_all(&request).expect("write tensor request");
        input.flush().expect("flush tensor request");
        let mut reply = vec![0; size * 83 * 4];
        pipe.output.read_exact(&mut reply).expect("read tensor reply");
        reply.chunks_exact(83 * 4).map(|row| {
            let mut values = row.as_chunks::<4>().0.iter().copied().map(f32::from_le_bytes);
            let policy = std::array::from_fn(|_| values.next().expect("81 policy logits"));
            let value = std::array::from_fn(|_| values.next().expect("two value predictions"));
            (policy, value)
        }).collect()
    })
}

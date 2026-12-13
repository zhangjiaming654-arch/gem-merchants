"""Portable worker protocol. Use a fixed-size DirectML graph if available, and CPU for recovery."""
import os
from pathlib import Path
import sys
import struct
from hashlib import sha256
base=Path(__file__).resolve().parent
sys.path[:0]=[str(base),str(base/'fast_arena/ort_local')]
os.environ['OPENBLAS_NUM_THREADS']='1'
import numpy as np
from compact_numpy import CompactEntity

def gpu(model):
    import onnxruntime as ort
    name=sha256(model.read_bytes()).hexdigest()[:16]+'-1.onnx'
    graph=base/name
    if not graph.exists():graph=base/'duel_ppo/campaigns/fast-duel-01'/name
    options=ort.SessionOptions()
    options.intra_op_num_threads=1
    options.enable_mem_pattern=False
    options.execution_mode=ort.ExecutionMode.ORT_SEQUENTIAL
    session=ort.InferenceSession(str(graph),sess_options=options,providers=[('DmlExecutionProvider',{'device_id':'0'})])
    def predict(x):
        return np.concatenate([np.concatenate(session.run(None,{'x':row[None]}),axis=1) for row in x])
    return predict

def serve(path):
    source,output=sys.stdin.buffer,sys.stdout.buffer
    try:
        predict=gpu(path)
    except Exception as error:
        print('GPU init unavailable, switching to NumPy',str(error)[:180],file=sys.stderr)
        predict=CompactEntity(path).predict
    output.write(b'SPENTY01')
    output.flush()
    while header:=source.read(4):
        size=struct.unpack('<I',header)[0]
        if not 1<=size<=8:raise ValueError('Invalid batch')
        x=np.frombuffer(source.read(size*31*48*4),'<f4').reshape(size,31,48)
        try:
            y=predict(x)
            if not np.isfinite(y).all():raise ArithmeticError('Nonfinite output')
        except Exception as error:
            print('GPU inference unavailable, switching to NumPy',str(error)[:180],file=sys.stderr)
            predict=CompactEntity(path).predict
            y=predict(x)
        output.write(y.astype('<f4',copy=False).tobytes())
        output.flush()
if __name__=='__main__':serve(Path(sys.argv[1]))

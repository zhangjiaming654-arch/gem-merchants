"""Experimental SPENTY01 NumPy backend. Only compute the final query for the output token."""
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
import entity_numpy_backend as base
from entity_numpy_backend import TOKENS, WIDTH, HEADS, HEAD_WIDTH, linear, layer_norm, gelu, np

class CompactEntity(base.Entity):
    def predict(self, tokens):
        x = linear(tokens, self.project) + self.identity
        for idx,(qkv, project, expand, contract, attn_norm, ff_norm) in enumerate(self.layers):
            queries, keys, values = linear(layer_norm(x, attn_norm), qkv).reshape(
                len(x), TOKENS, 3, HEADS, HEAD_WIDTH).transpose(2, 0, 3, 1, 4)
            # Other tokens can still contribute as keys and values.
            if idx == len(self.layers)-1:
                queries = queries[:,:,:1,:]
                x = x[:,:1,:]
            attn = (queries @ keys.swapaxes(-1,-2)) * (HEAD_WIDTH ** -0.5)
            attn -= attn.max(axis=-1,keepdims=True)
            np.exp(attn, out=attn)
            attn /= attn.sum(axis=-1,keepdims=True)
            heads = (attn @ values).transpose(0,2,1,3).reshape(x.shape)
            x += linear(heads, project)
            x += linear(gelu(linear(layer_norm(x, ff_norm), expand)), contract)
        cls = layer_norm(x[:,0], self.norm)
        return np.concatenate((linear(cls,self.policy),np.tanh(linear(cls,self.value))),axis=-1)

if __name__=='__main__':
    base.Entity=CompactEntity
    base.serve(Path(sys.argv[1]))

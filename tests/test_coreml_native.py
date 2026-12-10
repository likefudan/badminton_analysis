import numpy as np

from badminton.coreml_native import NativePose


class FakeModel:
    def __init__(self, batch, calls):
        self.batch, self.calls = batch, calls

    def predict(self, feed):
        x = feed["input"]
        assert x.shape[0] == self.batch
        self.calls.append(self.batch)
        # encode each crop's first pixel into the output so the order can be checked
        sx = np.zeros((self.batch, 17, 8), np.float32)
        sx[:, :, 0] = x[:, 0, 0, 0][:, None]
        return {"simcc_x": sx, "simcc_y": np.zeros((self.batch, 17, 8), np.float32)}


class FakeRTMPose:
    model_input_size = (4, 4)

    def preprocess(self, image, bbox):
        return np.full((4, 4, 3), bbox[0], np.float32), np.zeros(2), np.ones(2)

    def postprocess(self, outputs, center, scale):
        sx, _ = outputs
        return sx[:, :, 0][..., None].repeat(2, -1), np.ones((1, 17))


def make(calls):
    p = object.__new__(NativePose)
    p.rtmpose = FakeRTMPose()
    p.model_input_size = (4, 4)
    p._models = {b: FakeModel(b, calls) for b in (1, 2, 4)}
    return p


def test_people_batched_into_smallest_model_in_order():
    for n, expected in [(1, [1]), (2, [2]), (3, [4]), (5, [4, 1]), (6, [4, 2])]:
        calls = []
        kpts, scores = make(calls)(np.zeros((10, 10, 3)), [[i, 0, 1, 1] for i in range(n)])
        assert calls == expected
        assert kpts.shape == (n, 17, 2)
        np.testing.assert_array_equal(kpts[:, 0, 0], np.arange(n))


def _run(model, x):
    import onnxruntime as ort

    return ort.InferenceSession(model.SerializeToString(), providers=["CPUExecutionProvider"]).run(None, {"input": x})[0]


def test_spp_pools_chained_give_the_same_output():
    import onnx
    from onnx import TensorProto, helper

    from badminton.coreml_native import chain_spp_pools

    pool = lambda k, out: helper.make_node("MaxPool", ["input"], [out], kernel_shape=[k, k], pads=[k // 2] * 4, strides=[1, 1])  # noqa: E731
    # the 13 before the 9, as ONNX Runtime's optimiser may leave them: the nodes must be put back in order
    nodes = [pool(13, "p13"), pool(5, "p5"), pool(9, "p9"), helper.make_node("Concat", ["input", "p5", "p9", "p13"], ["out"], axis=1)]
    g = helper.make_graph(nodes, "spp", [helper.make_tensor_value_info("input", TensorProto.FLOAT, [1, 2, 20, 20])],
                          [helper.make_tensor_value_info("out", TensorProto.FLOAT, [1, 8, 20, 20])])
    m = helper.make_model(g, opset_imports=[helper.make_opsetid("", 11)], ir_version=7)
    x = np.random.RandomState(0).randn(1, 2, 20, 20).astype(np.float32)
    before = _run(m, x)
    assert chain_spp_pools(m.graph) == 2
    onnx.checker.check_model(m)
    assert all(list(a.ints) == [5, 5] for n in m.graph.node if n.op_type == "MaxPool" for a in n.attribute if a.name == "kernel_shape")
    np.testing.assert_array_equal(_run(m, x), before)


def test_wide_conv_split_by_input_channels():
    from onnx import TensorProto, helper, numpy_helper

    from badminton.coreml_native import split_wide_convs

    rng = np.random.RandomState(1)
    w, b = rng.randn(3, 8, 7, 7).astype(np.float32), rng.randn(3).astype(np.float32)
    g = helper.make_graph([helper.make_node("Conv", ["input", "w", "b"], ["out"], kernel_shape=[7, 7], pads=[3] * 4, name="final")], "c",
                          [helper.make_tensor_value_info("input", TensorProto.FLOAT, [2, 8, 8, 6])],
                          [helper.make_tensor_value_info("out", TensorProto.FLOAT, [2, 3, 8, 6])],
                          [numpy_helper.from_array(w, "w"), numpy_helper.from_array(b, "b")])
    m = helper.make_model(g, opset_imports=[helper.make_opsetid("", 11)], ir_version=7)
    x = rng.randn(2, 8, 8, 6).astype(np.float32)
    before = _run(m, x)
    assert split_wide_convs(m.graph, limit=7 * 7 * 4) == 1
    assert [n.op_type for n in m.graph.node] == ["Split", "Conv", "Conv", "Add"]
    np.testing.assert_allclose(_run(m, x), before, rtol=1e-5, atol=1e-5)
    assert split_wide_convs(m.graph, limit=7 * 7 * 4) == 0  # the halves are within the limit

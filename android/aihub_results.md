| 模型 | 方式 | 芯片 | ms | 峰值内存 MB | 层：NPU/GPU/CPU |
|---|---|---|---|---|---|
| tracknet | qnn_float | Snapdragon 8 Elite Gen 5 | 24.68 | 218.3 | 49/0/0 |
| tracknet | tflite_float | Snapdragon 8 Elite Gen 5 | 24.78 | 210.9 | 30/0/0 |
| tracknet | litert_fp16 | Snapdragon 8 Elite Gen 5 | 24.95 | 208.5 | 48/0/0 |
| tracknet | qnn_w8a16 | Snapdragon 8 Elite Gen 5 | 17.13 | 205.2 | 41/0/0 |
| tracknet | tflite_w8a16 | Snapdragon 8 Elite Gen 5 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| tracknet | qnn_w8a8 | Snapdragon 8 Elite Gen 5 | 8.59 | 234.1 | 43/0/0 |
| tracknet | tflite_w8a8 | Snapdragon 8 Elite Gen 5 | 7.29 | 200.2 | 38/0/0 |
| tracknet | qnn_float | Snapdragon 8 Elite | 32.42 | 187.5 | 49/0/0 |
| tracknet | tflite_float | Snapdragon 8 Elite | 32.39 | 195.4 | 30/0/0 |
| tracknet | litert_fp16 | Snapdragon 8 Elite | 33.13 | 196.7 | 48/0/0 |
| tracknet | qnn_w8a16 | Snapdragon 8 Elite | 24.19 | 172.4 | 41/0/0 |
| tracknet | tflite_w8a16 | Snapdragon 8 Elite | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| tracknet | qnn_float | Snapdragon 8 Gen 3 | 42.48 | 163.3 | 49/0/0 |
| tracknet | tflite_float | Snapdragon 8 Gen 3 | 41.55 | 156.9 | 30/0/0 |
| tracknet | litert_fp16 | Snapdragon 8 Gen 3 | 43.2 | 160.4 | 48/0/0 |
| tracknet | qnn_w8a16 | Snapdragon 8 Gen 3 | 30.14 | 267.4 | 41/0/0 |
| tracknet | tflite_w8a16 | Snapdragon 8 Gen 3 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| tracknet | qnn_float | Snapdragon 7 Gen 4 | profile FAILED: Failed to profile the model: Failed to call  |  | 0/0/0 |
| tracknet | tflite_float | Snapdragon 7 Gen 4 | 373.41 | 297.1 | 2/28/0 |
| tracknet | litert_fp16 | Snapdragon 7 Gen 4 | 373.38 | 298.7 | 2/28/18 |
| tracknet | qnn_w8a16 | Snapdragon 7 Gen 4 | profile FAILED: Failed to profile the model: Failed to call  |  | 0/0/0 |
| tracknet | tflite_w8a16 | Snapdragon 7 Gen 4 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| tracknet | qnn_w8a8 | Snapdragon 7 Gen 4 | profile FAILED: Failed to profile the model: Failed to call  |  | 0/0/0 |
| tracknet | tflite_w8a8 | Snapdragon 7 Gen 4 | 30.82 | 195.5 | 38/0/0 |
| yolox | qnn_float | Snapdragon 8 Elite Gen 5 | 5.41 | 157.8 | 373/0/0 |
| yolox | tflite_float | Snapdragon 8 Elite Gen 5 | 23.87 | 233.7 | 372/0/0 |
| yolox | litert_fp16 | Snapdragon 8 Elite Gen 5 | 6.28 | 214.0 | 487/0/0 |
| yolox | qnn_w8a16 | Snapdragon 8 Elite Gen 5 | 3.91 | 211.6 | 395/0/0 |
| yolox | tflite_w8a16 | Snapdragon 8 Elite Gen 5 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| yolox | qnn_w8a8 | Snapdragon 8 Elite Gen 5 | 2.03 | 188.2 | 401/0/0 |
| yolox | tflite_w8a8 | Snapdragon 8 Elite Gen 5 | 9.27 | 176.4 | 385/0/0 |
| yolox | qnn_float | Snapdragon 8 Elite | 7.15 | 137.9 | 373/0/0 |
| yolox | tflite_float | Snapdragon 8 Elite | 14.82 | 201.9 | 372/0/0 |
| yolox | litert_fp16 | Snapdragon 8 Elite | 7.55 | 193.3 | 487/0/0 |
| yolox | qnn_w8a16 | Snapdragon 8 Elite | 5.0 | 158.2 | 395/0/0 |
| yolox | tflite_w8a16 | Snapdragon 8 Elite | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| yolox | qnn_float | Snapdragon 8 Gen 3 | 9.54 | 185.6 | 373/0/0 |
| yolox | tflite_float | Snapdragon 8 Gen 3 | 22.78 | 158.2 | 372/0/0 |
| yolox | litert_fp16 | Snapdragon 8 Gen 3 | 10.48 | 154.3 | 487/0/0 |
| yolox | qnn_w8a16 | Snapdragon 8 Gen 3 | 6.84 | 220.9 | 395/0/0 |
| yolox | tflite_w8a16 | Snapdragon 8 Gen 3 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| yolox | qnn_float | Snapdragon 7 Gen 4 | profile FAILED: Failed to profile the model: Failed to call  |  | 0/0/0 |
| yolox | tflite_float | Snapdragon 7 Gen 4 | 102.12 | 370.4 | 4/350/18 |
| yolox | litert_fp16 | Snapdragon 7 Gen 4 | 93.08 | 328.8 | 9/357/121 |
| yolox | qnn_w8a16 | Snapdragon 7 Gen 4 | profile FAILED: Failed to profile the model: Failed to call  |  | 0/0/0 |
| yolox | tflite_w8a16 | Snapdragon 7 Gen 4 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| yolox | qnn_w8a8 | Snapdragon 7 Gen 4 | profile FAILED: Failed to profile the model: Failed to call  |  | 0/0/0 |
| yolox | tflite_w8a8 | Snapdragon 7 Gen 4 | 13.18 | 211.1 | 385/0/0 |
| rtmpose_b1 | qnn_float | Snapdragon 8 Elite Gen 5 | 0.69 | 161.9 | 259/0/0 |
| rtmpose_b1 | tflite_float | Snapdragon 8 Elite Gen 5 | 0.68 | 199.7 | 250/0/0 |
| rtmpose_b1 | litert_fp16 | Snapdragon 8 Elite Gen 5 | 0.68 | 188.3 | 320/0/0 |
| rtmpose_b1 | qnn_w8a16 | Snapdragon 8 Elite Gen 5 | 0.5 | 167.8 | 259/0/0 |
| rtmpose_b1 | tflite_w8a16 | Snapdragon 8 Elite Gen 5 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| rtmpose_b1 | qnn_float | Snapdragon 8 Elite | 0.79 | 150.8 | 259/0/0 |
| rtmpose_b1 | tflite_float | Snapdragon 8 Elite | 0.79 | 176.9 | 250/0/0 |
| rtmpose_b1 | litert_fp16 | Snapdragon 8 Elite | 0.79 | 178.9 | 320/0/0 |
| rtmpose_b1 | qnn_w8a16 | Snapdragon 8 Elite | 0.58 | 157.9 | 259/0/0 |
| rtmpose_b1 | tflite_w8a16 | Snapdragon 8 Elite | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| rtmpose_b1 | qnn_float | Snapdragon 8 Gen 3 | 0.96 | 311.2 | 259/0/0 |
| rtmpose_b1 | tflite_float | Snapdragon 8 Gen 3 | 0.97 | 258.4 | 250/0/0 |
| rtmpose_b1 | litert_fp16 | Snapdragon 8 Gen 3 | 0.98 | 314.3 | 320/0/0 |
| rtmpose_b1 | qnn_w8a16 | Snapdragon 8 Gen 3 | 0.79 | 225.6 | 259/0/0 |
| rtmpose_b1 | tflite_w8a16 | Snapdragon 8 Gen 3 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| rtmpose_b1 | qnn_float | Snapdragon 7 Gen 4 | profile FAILED: Failed to profile the model: Failed to call  |  | 0/0/0 |
| rtmpose_b1 | tflite_float | Snapdragon 7 Gen 4 | 12.74 | 126.7 | 6/211/33 |
| rtmpose_b1 | litert_fp16 | Snapdragon 7 Gen 4 | 13.32 | 259.6 | 9/211/100 |
| rtmpose_b1 | qnn_w8a16 | Snapdragon 7 Gen 4 | 1.41 | 162.7 | 259/0/0 |
| rtmpose_b1 | tflite_w8a16 | Snapdragon 7 Gen 4 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| rtmpose_b4 | qnn_float | Snapdragon 8 Elite Gen 5 | 1.99 | 152.1 | 259/0/0 |
| rtmpose_b4 | tflite_float | Snapdragon 8 Elite Gen 5 | 1.92 | 181.5 | 250/0/0 |
| rtmpose_b4 | litert_fp16 | Snapdragon 8 Elite Gen 5 | 2.02 | 184.5 | 319/0/0 |
| rtmpose_b4 | qnn_w8a16 | Snapdragon 8 Elite Gen 5 | 1.63 | 169.9 | 259/0/0 |
| rtmpose_b4 | tflite_w8a16 | Snapdragon 8 Elite Gen 5 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| rtmpose_b4 | qnn_w8a8 | Snapdragon 8 Elite Gen 5 | 0.78 | 171.1 | 262/0/0 |
| rtmpose_b4 | tflite_w8a8 | Snapdragon 8 Elite Gen 5 | 0.93 | 200.8 | 267/0/0 |
| rtmpose_b4 | qnn_float | Snapdragon 8 Elite | 2.42 | 162.9 | 259/0/0 |
| rtmpose_b4 | tflite_float | Snapdragon 8 Elite | 2.42 | 200.0 | 250/0/0 |
| rtmpose_b4 | litert_fp16 | Snapdragon 8 Elite | 2.44 | 196.2 | 319/0/0 |
| rtmpose_b4 | qnn_w8a16 | Snapdragon 8 Elite | 1.91 | 153.1 | 259/0/0 |
| rtmpose_b4 | tflite_w8a16 | Snapdragon 8 Elite | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| rtmpose_b4 | qnn_float | Snapdragon 8 Gen 3 | 3.08 | 217.2 | 259/0/0 |
| rtmpose_b4 | tflite_float | Snapdragon 8 Gen 3 | 3.01 | 278.1 | 250/0/0 |
| rtmpose_b4 | litert_fp16 | Snapdragon 8 Gen 3 | 3.07 | 271.3 | 319/0/0 |
| rtmpose_b4 | qnn_w8a16 | Snapdragon 8 Gen 3 | 2.68 | 202.9 | 259/0/0 |
| rtmpose_b4 | tflite_w8a16 | Snapdragon 8 Gen 3 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| rtmpose_b4 | qnn_float | Snapdragon 7 Gen 4 | profile FAILED: Failed to profile the model: Failed to call  |  | 0/0/0 |
| rtmpose_b4 | tflite_float | Snapdragon 7 Gen 4 | 33.88 | 263.8 | 6/211/33 |
| rtmpose_b4 | litert_fp16 | Snapdragon 7 Gen 4 | 35.42 | 238.1 | 8/211/100 |
| rtmpose_b4 | qnn_w8a16 | Snapdragon 7 Gen 4 | 4.93 | 186.3 | 259/0/0 |
| rtmpose_b4 | tflite_w8a16 | Snapdragon 7 Gen 4 | compile failed: When targeting TF-Lite, QuantizeLinear layer |  | 0/0/0 |
| rtmpose_b4 | qnn_w8a8 | Snapdragon 7 Gen 4 | 2.58 | 166.7 | 262/0/0 |
| rtmpose_b4 | tflite_w8a8 | Snapdragon 7 Gen 4 | 3.16 | 189.6 | 263/1/3 |

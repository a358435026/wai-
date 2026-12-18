// Deliberately synthetic fixtures. No ASR, model credentials, network egress or
// synthetic speech; the marker tone only exercises PCM delivery to the player.
const zh = ['这辆车多少钱？', '每辆 480 美元，不含运费。', '需要多久交货？', '交期为 15 天。'];
const foreign = {
  ar: ['كم سعر هذه الدراجة؟', 'سعر الوحدة 480 دولارًا أمريكيًا، ولا يشمل الشحن.', 'كم تستغرق مدة التسليم؟', 'مدة التسليم 15 يومًا.'],
  es: ['¿Cuánto cuesta esta bicicleta?', 'Cada unidad cuesta 480 dólares, sin incluir el envío.', '¿Cuánto tarda la entrega?', 'El plazo de entrega es de 15 días.'],
  en: ['How much is this bike?', 'Each unit costs 480 US dollars, excluding freight.', 'How long does delivery take?', 'Delivery takes 15 days.'],
  pt: ['Quanto custa esta bicicleta?', 'Cada unidade custa 480 dólares, sem o frete.', 'Qual é o prazo de entrega?', 'O prazo de entrega é de 15 dias.']
};

function tone(step) {
  const pcm = Buffer.alloc(9600);
  for (let i = 0; i < 4800; i++) {
    const fade = Math.min(i, 4799 - i, 300) / 300;
    pcm.writeInt16LE(Math.round(2400 * fade * Math.sin(i * Math.PI / 12000 * (360 + step * 80))), 2 * i);
  }
  return pcm.toString('base64');
}

export function demo(opts, send, fail) {
  let count = 0, voiced = 0, silence = 0, partner = opts.partner;
  queueMicrotask(() => send({ type: 'ready', demo: true }));

  function utterance(typed) {
    voiced = 0;
    silence = 0;
    const step = count % 4;
    let source = typed, translation, lang;
    if (opts.role === 'translator') {
      if (!foreign[opts.partner]) return fail('演示仅支持中文与阿拉伯语、英语、西班牙语和葡萄牙语。');
      if (!typed) {
        if (!opts.locked && step === 2) partner = opts.partner === 'es' ? 'ar' : 'es';
        if (step === 0) partner = opts.partner;
        source = step % 2 ? zh[step] : foreign[partner][step];
      }
      if (zh.includes(source)) {
        translation = foreign[partner][zh.indexOf(source)];
        lang = partner;
      } else {
        for (const [language, phrases] of Object.entries(foreign)) {
          if (phrases.includes(source)) {
            translation = zh[phrases.indexOf(source)];
            lang = 'zh';
            if (!opts.locked) partner = language;
            break;
          }
        }
      }
      if (!translation) return fail('演示仅支持预设例句，可输入“这辆车多少钱？”');
    } else {
      source = typed || '报价时要确认什么？';
      translation = '这是流程演示。报价前请确认车型、数量、币种和运费。';
      lang = 'zh';
    }
    const id = ++count;
    send({ type: 'source', id, text: source });
    send({ type: 'translation', id, text: translation });
    send({ type: 'audio', id, seq: 0, pcm: tone(step), lang });
    send({ type: 'done', id });
  }

  return {
    audio(pcm) {
      let high = 0;
      for (let i = 0; i < pcm.length; i += 2) {
        if (Math.abs(pcm.readInt16LE(i)) > 500) high++;
      }
      if (high > pcm.length / 40) {
        voiced += pcm.length / 32;
        silence = 0;
      } else if (voiced > 0) {
        silence += pcm.length / 32;
        if (silence >= 360) {
          if (voiced >= 100) utterance();
          else voiced = 0;
        }
      }
    },
    text: utterance,
    finish() {
      if (voiced >= 100) utterance();
      send({ type: 'finished' });
    },
    stop() { voiced = 0; }
  };
}

const fs = require('fs');
const vm = require('vm');
const path = require('path');
const html = fs.readFileSync(path.join(__dirname, '../WatermarkCamera/RouteWeb/index.html'), 'utf8');
const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)];
if (!html.includes('id="receiptGoodsBtn"') || !html.includes('id="receiptGoodsPanel"')) throw new Error('缺少独立接奶汇总入口');
if (!html.includes('function parseReceiptRows') || !html.includes('未识别到接奶表')) throw new Error('接奶表缺少独立表头校验');
if (!html.includes("action:'importReceiptSummary'") || !html.includes("const f=document.getElementById('receiptFileInput');if(f)f.click()")) throw new Error('接奶文件没有走独立 SheetJS 导入桥接');
if (!html.includes('class="summary-item"')) throw new Error('商品行分隔或商品水印缺失');
if (!html.includes('function cleanNote') || !html.includes('function orderCopyText')) throw new Error('完整水印/复制文案函数缺失');
if (html.includes('【新客】')) throw new Error('页面仍包含新客标识');
const parserSource = fs.readFileSync(path.join(__dirname, '../WatermarkCamera/RouteFileParser.swift'), 'utf8');
if (!parserSource.includes('if name.hasSuffix("/"), compressedSize == 0') || !parserSource.includes('pos = dataStart') || !parserSource.includes('continue')) {
  throw new Error('XLSX ZIP 解析器没有跳过空目录项，部分 WPS 文件会无法识别');
}
if (!/let gs=/.test(html)) throw new Error('组团列表必须可随路单更新');
if (!/gs=\[\.\.\.fixed\.filter\(g=>all\.includes\(g\)\)/.test(html)) throw new Error('导入路单后未刷新组团列表');
const script = scripts.at(-1)?.[1];
if (!script) throw new Error('找不到路单业务脚本');

const elements = new Map();
const messages = [];
const context = vm.createContext({
  console,
  document: {
    getElementById: (id) => { if (!elements.has(id)) elements.set(id, { hidden: true, textContent: '', innerHTML: '', value: '', style: { display: 'none' }, querySelectorAll: () => [], classList: { toggle() {} }, setAttribute() {} }); return elements.get(id); },
    querySelector: () => ({ classList: { toggle() {} } })
  },
  window: { webkit: { messageHandlers: { clipboardBridge: { postMessage: (m) => messages.push(m) } } } },
  IN_APP: true,
  localStorage: { getItem: () => null, setItem() {} },
  navigator: {},
  setTimeout,
  confirm: () => true
});
if (scripts.length > 1) vm.runInContext(scripts[0][1], context);
vm.runInContext(script, context);
vm.runInContext('IN_APP = true', context);
const tests = `
const headers=['配送地址','今日配送','收货人手机号','收货人姓名','金额','路单备注'];
const rows=[
 ['新希望乳业配送路单','','','','',''],
 ['配送人员：','天宇3','','','',''],
 ['应送总数：87','','','','',''],
 headers,
 ['中天花园桃花园C-08-0102','3-玻璃瓶24','','','900',''],
 ['中天花园玉兰园02-03物业办公室','3-初心自立袋,3-彩云牧语A2鲜奶','','','382',''],
 ['中天未来方舟C2组团02-01-0601','','','','30','（山花）'],
 ['城市魔方1栋02-0302','1-高钙','','','',''],
 ['恒大雅苑03栋1201','2-玻璃瓶鲜奶','','','',''],
 ['应送总数：87','','','','','']
];
const orders=rowsToOrders(rows);
if(orders.length!==5)throw Error('预期识别5条有效配送商品，实际'+orders.length);
if(orders[0].g!=='中天花园桃花园'||orders[0].b!=='C栋')throw Error('桃花园未正确识别或分栋: '+JSON.stringify(orders[0]));
if(orders[1].g!=='中天花园玉兰园'||orders[1].b!=='02栋'||orders[1].items.length!==2)throw Error('玉兰园/多商品解析失败: '+JSON.stringify(orders[1]));
if(orders[2].g!=='中天未来方舟C2组团'||orders[2].b!=='02栋')throw Error('缺商品续行的前一组团/楼栋没有沿用: '+JSON.stringify(orders[2]));
if(orders[3].g!=='城市魔方'||orders[3].b!=='1栋')throw Error('动态小区识别失败: '+JSON.stringify(orders[3]));
if(orders[4].g!=='恒大雅苑'||orders[4].b!=='03栋')throw Error('动态小区识别失败: '+JSON.stringify(orders[4]));
const city=orders.map(o=>o.g);
if(!city.includes('中天花园桃花园')||!city.includes('城市魔方')||!city.includes('恒大雅苑'))throw Error('动态分组列表丢失小区');
const receiptHeaders=['序号','配送员','合计','小黄金','玻璃瓶24','彩云牧语A2鲜奶','签收人'];
const receiptRows=[['接奶清点'],receiptHeaders,['1','配送1',54,2,12,1,''],['2','配送2',36,1,9,0,''],['合计','3',90,3,21,1,'']];
const receipt=parseReceiptRows(receiptRows);
if(receipt.length!==3||receipt[0][0]!=='玻璃瓶24'||receipt[0][1]!==21||!receipt.some(x=>x[0]==='彩云牧语A2鲜奶'&&x[1]===1))throw Error('接奶汇总没有使用合计行或商品数量错误: '+JSON.stringify(receipt));
const roadRows=[['地址','配送员','合计','今日配送'],['小区1栋101','配送1',1,'1-玻璃瓶鲜奶']];
let rejected=false;try{parseReceiptRows(roadRows)}catch(e){rejected=e.message.includes('配送员')};if(!rejected)throw Error('接奶入口未拒绝路单文件');
'PASS: route import, independent receipt summary, separator and evidence watermark';
`;
console.log(vm.runInContext(tests, context));
vm.runInContext(`data=[{id:'wm',g:'中天甜蜜小镇02组团',b:'06栋',a:'中天甜蜜小镇02组团06-3306',t:'06-3306',n:'不能晚点，不锁（新客）',items:[{name:'彩云牧语A2鲜奶',q:1}],p:'1-彩云牧语A2鲜奶'}];gs=[data[0].g];group=gs[0];building=data[0].b;active=data[0];show();openOrder('wm')`, context);
const waterText = elements.get('water')?.textContent || '';
const copiedText = messages.at(-1)?.text || '';
const expectedCopy = '中天甜蜜小镇02组团06-3306(不能晚点，不锁)\t 彩云牧语A2鲜奶x1';
if (!waterText.endsWith(expectedCopy)) throw new Error('水印没有完整地址/备注/商品：'+JSON.stringify(waterText));
if (copiedText !== expectedCopy) throw new Error('剪贴板与订单文案不一致：'+JSON.stringify(copiedText));
if (waterText.includes('新客') || copiedText.includes('新客')) throw new Error('新客标记未清除');
console.log('PASS: opened-order watermark and clipboard carry identical full text without new-customer marker');if (process.env.RECEIPT_SAMPLE_XLSX) {
  const bytes = fs.readFileSync(process.env.RECEIPT_SAMPLE_XLSX);
  const workbook = context.XLSX.read(new Uint8Array(bytes), { type: 'array' });
  const rows = context.XLSX.utils.sheet_to_json(workbook.Sheets[workbook.SheetNames[0]], { header: 1, defval: '' });
  const summary = vm.runInContext(`parseReceiptRows(${JSON.stringify(rows)})`, context);
  const glass24 = summary.find(([name]) => name === '玻璃瓶24');
  const a2 = summary.find(([name]) => name === '彩云牧语A2鲜奶');
  if (rows.at(-1)?.[0] !== '合计' || !glass24 || glass24[1] !== 47 || !a2 || a2[1] !== 13 || summary.length !== 19) {
    throw new Error(`真实接奶文件汇总不符: ${JSON.stringify(summary)}`);
  }
  console.log('PASS: provided intake workbook, 19 products; 玻璃瓶24×47; 彩云牧语A2鲜奶×13');
}

const fs = require('fs');
const vm = require('vm');
const path = require('path');
const html = fs.readFileSync(path.join(__dirname, '../WatermarkCamera/RouteWeb/index.html'), 'utf8');
if (!/let gs=/.test(html)) throw new Error('组团列表必须可随路单更新');
if (!/gs=\[\.\.\.fixed\.filter\(g=>all\.includes\(g\)\)/.test(html)) throw new Error('导入路单后未刷新组团列表');
const script = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].at(-1)?.[1];
if (!script) throw new Error('找不到路单业务脚本');

const context = vm.createContext({
  console,
  document: {
    getElementById: () => ({ hidden: true, textContent: '', innerHTML: '', querySelectorAll: () => [], classList: { toggle() {} }, setAttribute() {} }),
    querySelector: () => ({ classList: { toggle() {} } })
  },
  window: {},
  localStorage: { getItem: () => null, setItem() {} },
  navigator: {},
  setTimeout,
  confirm: () => true
});
vm.runInContext(script, context);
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
'PASS: header scan, duplicate-community separation, continuation rows, multi-products, unknown communities';
`;
console.log(vm.runInContext(tests, context));

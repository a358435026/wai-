#if !SUISHENG_EMBEDDED
import SwiftUI
import UniformTypeIdentifiers

struct VelaQuoteView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("vela.catalog") private var catalog = Data()
    @State private var importing = false
    @State private var share = false
    @State private var sku = ""
    @State private var name = ""
    @State private var price = ""
    @State private var quantity = ""
    @State private var days = ""
    @State private var freight: Bool?
    @State private var error = ""
    @State private var preview = ""

    private var draft: String? {
        VelaProduct(sku: sku, name: name, usd: price.replacingOccurrences(of:",",with:"."))
            .draft(quantity: quantity, freight: freight, days: days)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Button("从文件导入产品目录") { importing = true }
                        .accessibilityIdentifier("velaImport")
                    if let items = try? VelaProduct.load(catalog) {
                        Menu("选择商品（\(items.count)）") {
                            ForEach(items) { item in
                                Button(item.sku + " · " + item.name) {
                                    sku = item.sku; name = item.name; price = item.usd
                                    quantity = ""; days = ""; freight = nil
                                }
                            }
                        }
                        Button("移除本机目录", role:.destructive) { catalog = Data() }
                    }
                    if !error.isEmpty { Text(error).foregroundStyle(Color.red) }
                } footer: {
                    Text("只在本机读取 JSON 中的 sku、name 和 usd。请使用可公开的产品名称及销售价，不填成本价。也可直接手填。")
                }
                Section("报价信息") {
                    TextField("型号 / SKU", text:$sku).accessibilityIdentifier("velaSKU")
                    TextField("对外品名", text:$name)
                    TextField("美元单价", text:$price).keyboardType(.decimalPad)
                    TextField("数量", text:$quantity).keyboardType(.numberPad)
                    TextField("交期（天）", text:$days).keyboardType(.numberPad)
                    Picker("运费",selection:$freight) {
                        Text("请选择").tag(nil as Bool?)
                        Text("不含运费").tag(Optional(false))
                        Text("含运费").tag(Optional(true))
                    }
                }
                Section {
                    if let draft {
                        Text(draft).monospacedDigit().textSelection(.enabled)
                        Button {
                            preview = draft
                            share = true
                        } label: {
                            Label("确认并分享…",systemImage:"square.and.arrow.up")
                        }.accessibilityIdentifier("velaShare")
                    } else {
                        Text("填写完整后可预览英文报价。单价支持两位小数，数量和交期须为正整数。")
                            .foregroundStyle(.secondary)
                    }
                } header: { Text("报价预览") } footer: {
                    Text("请核对金额、运费及交期。分享时自行选择收件人。")
                }
            }
            .navigationTitle("报价单").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("收起键盘") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil) }
                }
            }
            .fileImporter(isPresented:$importing, allowedContentTypes:[.json]) { result in
                do {
                    let url = try result.get()
                    let didAccess = url.startAccessingSecurityScopedResource()
                    defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                    let handle = try FileHandle(forReadingFrom:url)
                    defer { try? handle.close() }
                    let items = try VelaProduct.load(try handle.read(upToCount:512_001) ?? Data())
                    catalog = try JSONEncoder().encode(items)
                    error = ""
                } catch { self.error = error.localizedDescription }
            }
            .sheet(isPresented:$share) { VelaQuoteShare(text:preview) }
        }
        .navigationViewStyle(.stack)
    }
}

private struct VelaQuoteShare: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems:[text],applicationActivities:nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif

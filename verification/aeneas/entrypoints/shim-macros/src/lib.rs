//! Identity stand-ins for Soroban procedural attributes so production files
//! carrying `#[contract]`, `#[contractimpl]`, `#[contracttype]`,
//! `#[contracterror]`, `#[contractevent]`, and `#[contractclient]` compile
//! verbatim without expanding host XDR glue.
//!
//! `#[contractevent]` also generates a `.publish(&self, env: &soroban_sdk::Env)`
//! method on the struct so verbatim callers (`Event { ... }.publish(env)`)
//! type-check unchanged.
extern crate proc_macro;
use proc_macro::TokenStream;

#[proc_macro_attribute]
pub fn contract(_attr: TokenStream, item: TokenStream) -> TokenStream {
    item
}

#[proc_macro_attribute]
pub fn contractimpl(_attr: TokenStream, item: TokenStream) -> TokenStream {
    item
}

#[proc_macro_attribute]
pub fn contracttype(_attr: TokenStream, item: TokenStream) -> TokenStream {
    item
}

#[proc_macro_attribute]
pub fn contracterror(_attr: TokenStream, item: TokenStream) -> TokenStream {
    item
}

#[proc_macro_attribute]
pub fn contractclient(attr: TokenStream, item: TokenStream) -> TokenStream {
    // Parse `name = "ClientName"` from attribute
    let attr_str = attr.to_string();
    let client_name = extract_client_name(&attr_str);
    let Some(client_name) = client_name else {
        return item;
    };

    // Find the trait body `{ ... }` and parse method signatures.
    let methods = parse_trait_methods(item.clone());
    let mut generated = format!(
        "pub struct {client_name}<'a> {{ _env: &'a soroban_sdk::Env, _address: soroban_sdk::Address }}
impl<'a> {client_name}<'a> {{
    pub fn new(env: &'a soroban_sdk::Env, address: &soroban_sdk::Address) -> Self {{
        Self {{ _env: env, _address: address.clone() }}
    }}
"
    );
    for (mname, params, ret) in methods {
        let param_list: String = params
            .iter()
            .enumerate()
            .map(|(i, ty)| format!("_p{i}: &{ty}"))
            .collect::<Vec<_>>()
            .join(", ");
        let ret_ty = if ret.is_empty() { "()".to_string() } else { ret };
        let try_ok_ty = unwrap_result_ok_type(&ret_ty).unwrap_or_else(|| ret_ty.clone());
        generated.push_str(&format!(
            "    pub fn {mname}(&self, {param_list}) -> {ret_ty} {{ unimplemented!(\"contract client\") }}\n"
        ));
        generated.push_str(&format!(
            "    pub fn try_{mname}(&self, {param_list}) -> Result<Result<{try_ok_ty}, soroban_sdk::Error>, Result<soroban_sdk::Error, soroban_sdk::Error>> {{ unimplemented!(\"contract client\") }}\n"
        ));
    }
    generated.push_str("}\n");

    let mut out = item.to_string();
    out.push('\n');
    out.push_str(&generated);
    out.parse().unwrap_or(item)
}

fn unwrap_result_ok_type(ty: &str) -> Option<String> {
    let trimmed = ty.trim();
    let rest = trimmed.strip_prefix("Result")?.trim();
    let inner = rest.strip_prefix('<')?.strip_suffix('>')?;
    let mut depth = 0usize;
    for (idx, ch) in inner.char_indices() {
        match ch {
            '<' | '(' | '[' => depth += 1,
            '>' | ')' | ']' => depth = depth.saturating_sub(1),
            ',' if depth == 0 => return Some(inner[..idx].trim().to_string()),
            _ => {}
        }
    }
    None
}

fn extract_client_name(attr_str: &str) -> Option<String> {
    let idx = attr_str.find('"')?;
    let rest = &attr_str[idx + 1..];
    let end = rest.find('"')?;
    Some(rest[..end].to_string())
}

fn parse_trait_methods(item: TokenStream) -> Vec<(String, Vec<String>, String)> {
    use proc_macro::{Delimiter, TokenTree};
    let mut body_stream = None;
    for tt in item {
        if let TokenTree::Group(g) = tt {
            if g.delimiter() == Delimiter::Brace {
                body_stream = Some(g.stream());
                break;
            }
        }
    }
    let Some(body) = body_stream else {
        return Vec::new();
    };
    let tokens: Vec<TokenTree> = body.into_iter().collect();
    let mut out = Vec::new();
    let mut i = 0;
    while i < tokens.len() {
        if tokens[i].to_string() == "fn" && i + 2 < tokens.len() {
            let mname = tokens[i + 1].to_string();
            let params = if let TokenTree::Group(g) = &tokens[i + 2] {
                parse_params(g.stream())
            } else {
                Vec::new()
            };
            let mut j = i + 3;
            let mut ret = String::new();
            // Look for `->` before `;` or `{`
            if j + 1 < tokens.len()
                && tokens[j].to_string() == "-"
                && tokens[j + 1].to_string() == ">"
            {
                j += 2;
                let mut parts = Vec::new();
                while j < tokens.len() {
                    let s = tokens[j].to_string();
                    if s == ";" || matches!(&tokens[j], TokenTree::Group(g) if g.delimiter() == Delimiter::Brace) {
                        break;
                    }
                    parts.push(s);
                    j += 1;
                }
                ret = parts.join(" ");
            }
            out.push((mname, params, ret));
            i = j + 1;
        } else {
            i += 1;
        }
    }
    out
}

fn parse_params(stream: TokenStream) -> Vec<String> {
    use proc_macro::TokenTree;
    // Split top-level tokens by `,`
    let mut groups: Vec<Vec<TokenTree>> = vec![Vec::new()];
    let mut angle_depth = 0usize;
    for tt in stream {
        let s = tt.to_string();
        if s == "<" {
            angle_depth += 1;
            groups.last_mut().unwrap().push(tt);
        } else if s == ">" {
            angle_depth = angle_depth.saturating_sub(1);
            groups.last_mut().unwrap().push(tt);
        } else if s == "," && angle_depth == 0 {
            groups.push(Vec::new());
        } else {
            groups.last_mut().unwrap().push(tt);
        }
    }
    let mut params = Vec::new();
    for (idx, grp) in groups.into_iter().enumerate() {
        if grp.is_empty() {
            continue;
        }
        // Skip first `env: Env` parameter
        if idx == 0 {
            let first_name = grp[0].to_string();
            if first_name == "env" || first_name == "_env" {
                continue;
            }
        }
        // Take everything after the first `:`
        if let Some(colon) = grp.iter().position(|t| t.to_string() == ":") {
            let ty: String = grp[colon + 1..]
                .iter()
                .map(|t| t.to_string())
                .collect::<Vec<_>>()
                .join(" ");
            params.push(ty);
        }
    }
    params
}

#[proc_macro_attribute]
pub fn contractevent(_attr: TokenStream, item: TokenStream) -> TokenStream {
    let text = item.to_string();
    // Extract struct name after `struct `
    let mut name = None;
    let mut tokens = item.clone().into_iter().peekable();
    while let Some(tok) = tokens.next() {
        if tok.to_string() == "struct" {
            if let Some(ident) = tokens.next() {
                name = Some(ident.to_string());
                break;
            }
        }
    }
    if let Some(struct_name) = name {
        let extra = format!(
            "impl {} {{ pub fn publish(&self, _env: &soroban_sdk::Env) {{}} }}",
            struct_name
        );
        let mut combined = text;
        combined.push_str(&extra);
        combined.parse().unwrap_or(item)
    } else {
        item
    }
}

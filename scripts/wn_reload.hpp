// Included in the pinned Odin LLVM backend. Only used for Linux x86-64 dev builds.
// A patch borrows the base library's globals, runtime, type table and procedures.
// Exit 75 asks the watcher to rebuild the base instead of publishing a patch.
struct WnBody {
    Entity *entity;
    AstFile *file;
    isize begin, end;
    u64 digest;
    bool changed;
};
static Array<WnBody> wn_bodies;

static bool wn_source(AstFile *file) {
    static char const *path_root = getenv("WN_RELOAD_ROOT");
    static String root = make_string((u8 const *)path_root, strlen(path_root));
    if (!string_starts_with(file->fullpath, root)) return false;
    String path = substring(file->fullpath, root.len, file->fullpath.len);
    return string_starts_with(path, str_lit("/app/")) || string_starts_with(path, str_lit("/marmot/"));
}

static void wn_index(lbModule *m) {
    CheckerInfo *info = m->info;
    GB_ASSERT(m->gen->modules.count == 1);
    auto files = array_make<AstFile *>(heap_allocator());
    for (auto const &entry : info->packages) {
        for (AstFile *f : entry.value->files) if (wn_source(f)) array_add(&files, f);
    }
    array_sort(files, [](void const *a, void const *b) -> int {
        return string_compare((*(AstFile **)a)->fullpath, (*(AstFile **)b)->fullpath);
    });
    wn_bodies = array_make<WnBody>(heap_allocator());
    for (Entity *e : info->entities) {
        if (e->kind != Entity_Procedure || !(e->scope->flags & ScopeFlag_File) ||
            !e->min_dep_count.load() || e->Procedure.is_foreign || e->Procedure.is_export ||
            e->Procedure.is_anonymous || e->Procedure.link_name.len || !e->decl_info ||
            e->token.string == "app_main" || e->token.string == "main") continue;
        if (e->decl_info->entity.load() != e || !e->decl_info->proc || e->decl_info->proc->para_poly_original) continue;
        Ast *lit = e->decl_info->proc_lit;
        if (!lit || !wn_source(lit->file()) || !lit->ProcLit.body ||
            lit->ProcLit.inlining == ProcInlining_inline || is_type_polymorphic(e->type) ||
            base_type(e->type)->Proc.is_poly_specialized) continue;
        bool lifecycle = false;
        for (Entity *init : info->init_procedures) lifecycle |= init == e;
        for (Entity *fini : info->fini_procedures) lifecycle |= fini == e;
        if (lifecycle) continue;
        Ast *body = lit->ProcLit.body;
        Token last = ast_end_token(body);
        WnBody item = {e, lit->file(), ast_token(body).pos.offset, last.pos.offset + last.string.len};
        u8 *start = item.file->tokenizer.start + item.begin;
        isize size = item.end - item.begin;
        GB_ASSERT(size > 0 && start + size <= item.file->tokenizer.end);
        // Static storage and local types can outlive a call. A generic in
        // the base may still use the old stride of a locally declared row.
        if (memmem(start, size, "static", 6) || memmem(start, size, "::", 2) ||
            memmem(start, size, "struct", 6) || memmem(start, size, "union", 5) ||
            memmem(start, size, "enum", 4) || memmem(start, size, "distinct", 8) ||
            memmem(start, size, "bit_field", 9) || memmem(start, size, "bit_set", 7)) continue;
        item.digest = fnv64a(start, size);
        array_add(&wn_bodies, item);
    }
    array_sort(wn_bodies, [](void const *a, void const *b) -> int {
        auto x = (WnBody const *)a, y = (WnBody const *)b;
        int order = string_compare(x->file->fullpath, y->file->fullpath);
        return order ? order : int(x->begin - y->begin);
    });
    // Several specializations can share a single source span. Leave those
    // spans in the ABI digest rather than switching only one specialization.
    isize unique = 0;
    for (isize i = 0; i < wn_bodies.count;) {
        isize next = i + 1;
        while (next < wn_bodies.count && wn_bodies[next].file == wn_bodies[i].file &&
               wn_bodies[next].begin < wn_bodies[i].end) next++;
        if (next == i + 1) wn_bodies[unique++] = wn_bodies[i];
        i = next;
    }
    wn_bodies.count = unique;
    // Hash the compiler's own input bytes outside eligible bodies, including
    // signatures, imports, types, attributes, and global initializers.
    isize index = 0;
    u64 abi = 0;
    for (AstFile *f : files) {
        abi = fnv64a(f->fullpath.text, f->fullpath.len, abi);
        u8 *start = f->tokenizer.start;
        isize cursor = 0;
        while (index < wn_bodies.count && wn_bodies[index].file == f) {
            auto &item = wn_bodies[index++];
            GB_ASSERT(cursor <= item.begin);
            abi = fnv64a(start + cursor, item.begin - cursor, abi);
            cursor = item.end;
        }
        abi = fnv64a(start + cursor, f->tokenizer.end - start - cursor, abi);
    }
    GB_ASSERT(index == wn_bodies.count && index > 0);
    for (auto const &tt : info->type_info_types_hash_map) abi = fnv64a(&tt.hash, sizeof(tt.hash), abi);
    // Compare with the last published revision, not the original app. A
    // failed compile or link must not consume any changes in the next save.
    char const *path = getenv("WN_RELOAD_INDEX");
    FILE *previous = nullptr;
    if (getenv("WN_RELOAD_OBJECT")) {
        previous = fopen(path, "rb");
        if (!previous) exit(75);
    }
    FILE *next = fopen(getenv("WN_RELOAD_NEXT"), "wb");
    if (!next) exit(1);
    auto compare = [&](u64 value) {
        if (fwrite(&value, sizeof(value), 1, next) != 1) exit(1);
        if (!previous) return false;
        u64 old;
        if (fread(&old, sizeof(old), 1, previous) != 1) exit(75);
        return value != old;
    };
    if (compare(abi) || compare(index)) exit(75);
    for (auto &item : wn_bodies) item.changed = compare(item.digest);
    if (fclose(next)) exit(1);
    if (previous) fclose(previous);
}

static void wn_external(LLVMValueRef v) {
    LLVMSetLinkage(v, LLVMExternalLinkage);
    LLVMSetVisibility(v, LLVMDefaultVisibility);
}

static void wn_dispatch(lbModule *m, bool patch) {
    LLVMTypeRef ptr = LLVMPointerTypeInContext(m->ctx, 0);
    auto targets = array_make<LLVMValueRef>(heap_allocator(), wn_bodies.count);
    gbString assembly = gb_string_make(heap_allocator(), ".text\n");
    for (isize i = 0; i < wn_bodies.count; i++) {
        auto &item = wn_bodies[i];
        targets[i] = LLVMConstNull(ptr);
        lbProcedure *p = item.entity->code_gen_procedure.load();
        if (!p && patch && !item.changed) continue;
        GB_ASSERT(p && p->value);
        LLVMValueRef fn = p->value;
        char name[64];
        snprintf(name, sizeof(name), "wn_entry_%td", i);
        if (patch && !item.changed) {
            LLVMSetValueName2(fn, name, strlen(name));
            continue;
        }
        // Redirect calls and stored procedure pointers alike. The tail jump
        // preserves Odin's hidden context, return storage and stack arguments.
        auto entry = LLVMAddFunction(m->mod, name, LLVMGlobalGetValueType(fn));
        LLVMSetFunctionCallConv(entry, LLVMGetFunctionCallConv(fn));
        LLVMReplaceAllUsesWith(fn, entry);
        LLVMSetLinkage(fn, LLVMInternalLinkage);
        LLVMSetVisibility(fn, LLVMDefaultVisibility);
        targets[i] = fn;
        if (!patch) {
            assembly = gb_string_append_fmt(assembly,
                ".p2align 4\n.globl %s\n.type %s,@function\n%s:\n"
                "movq wn_dispatch_table(%%rip), %%r11\njmp *%td(%%r11)\n", name, name, name, i * 8);
        }
    }
    auto values = LLVMConstArray(ptr, targets.data, targets.count);
    auto table = LLVMAddGlobal(m->mod, LLVMTypeOf(values), patch ? "wn_changes" : "wn_originals");
    LLVMSetInitializer(table, values);
    if (!patch) {
        LLVMAppendModuleInlineAsm(m->mod, assembly, gb_string_length(assembly));
        auto current = LLVMAddGlobal(m->mod, ptr, "wn_dispatch_table");
        LLVMSetInitializer(current, table);
        LLVMSetVisibility(current, LLVMProtectedVisibility);
        auto word = LLVMInt64TypeInContext(m->ctx);
        auto count = LLVMAddGlobal(m->mod, word, "wn_dispatch_count");
        LLVMSetInitializer(count, LLVMConstInt(word, targets.count, false));
    }
    for (auto const &entry : m->procedures) {
        lbProcedure *p = entry.value;
        if (!p->entity || p->is_foreign || !p->value) continue;
        if (patch && !LLVMIsDeclaration(p->value)) continue;
        if (p->entity->scope->flags & ScopeFlag_File) wn_external(p->value);
    }
    if (!patch) {
        for (auto *var : m->global_variables) wn_external(var->var.value);
        wn_external(lb_global_type_info_data_ptr(m).value);
    }
}

static void wn_emit_patch(lbModule *m, char *path) {
    // Only materialize declarations for the running program's data. Do not
    // emit a second runtime, startup routine, or copy of any global state.
    // The global declaration pass already queued the package initializers.
    for (lbProcedure *p = nullptr; mpsc_dequeue(&m->procedures_to_generate, &p); ) {
        GB_ASSERT(p->generate_body == lb_global_init_procedure_generate_body);
        LLVMDeleteFunction(p->value);
    }
    auto data = lb_global_type_info_data_ptr(m).value;
    LLVMSetInitializer(data, nullptr);
    wn_external(data);
    for (auto *var : m->global_variables) {
        Entity *e = var->decl->entity;
        String name = lb_get_entity_name(m, e);
        auto g = LLVMAddGlobal(m->mod, lb_type(m, e->type), alloc_cstring(permanent_allocator(), name));
        lb_apply_thread_local_model(g, e->Variable.thread_local_model);
        lbValue value = {g, alloc_type_pointer(e->type)};
        lb_add_entity(m, e, value);
        lb_add_member(m, name, value);
    }
    for (auto &item : wn_bodies) {
        if (item.changed) lb_generate_procedure(m, lb_create_procedure(m, item.entity));
    }
    for (lbProcedure *p = nullptr; mpsc_dequeue(&m->procedures_to_generate, &p); ) {
        if (!p->entity || !(p->entity->scope->flags & ScopeFlag_File)) lb_generate_procedure(m, p);
    }
    wn_dispatch(m, true);
    if (LLVMVerifyModule(m->mod, LLVMPrintMessageAction, nullptr)) exit(75);
    char *error = nullptr;
    if (LLVMTargetMachineEmitToFile(m->target_machine, m->mod, path, LLVMObjectFile, &error)) {
        fprintf(stderr, "dev: %s\n", error);
        exit(75);
    }
    exit(0);
}

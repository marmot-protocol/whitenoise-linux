// Helper-only ufbx adapter. Scene pointers and borrowed arrays never cross IPC.
#include "ufbx.h"
#include "fbx_shim.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

// The unit-sphere fit covers the animation, not just the rest pose,
// or a model that walks away from the origin drifts out of the tile.
// Sampling costs one full skinning pass per sample at load, so it is
// capped; past that a big model keeps the rest-pose fit.
#define FBX_FIT_SAMPLES 8
#define FBX_FIT_MAX_TRIS 200000

// One mesh instance: an FBX mesh can hang off several nodes, and each
// placement is its own run of triangles.
typedef struct fbx_part {
    ufbx_node *node;
    ufbx_mesh *mesh;
    ufbx_skin_deformer *skin; // NULL when the instance is static
    int32_t bone_base;        // offset of its clusters in the global table
} fbx_part;

struct fbx_scene {
    ufbx_scene *scene;
    fbx_model model;

    // Skinning inputs, kept in geometry space: eval re-poses these
    // rather than trying to undo the rest-pose world transform.
    float *geo;       // num_tris*9
    float *geo_nrm;   // num_tris*9
    int32_t *vidx;    // num_tris*3, logical vertex index inside the part
    int32_t *tripart; // num_tris, index into parts

    fbx_part *parts;
    int32_t num_parts;

    ufbx_skin_cluster **clusters; // global bone table, parts index into it
    int32_t num_clusters;

    // Per-eval scratch, sized once at open.
    ufbx_matrix *world; // one per scene node
    uint8_t *world_done;

    // Unit-sphere fit over the rest pose widened by sampled animation
    // poses (see fit_animation), reused by eval so a take can't make
    // the model jump scale between frames.
    float center[3];
    float radius;
};

static int32_t eval_raw(fbx_scene *s, int32_t anim_index, double time, float *out_pos,
                        float *out_nrm);
static void fit_animation(fbx_scene *s, float *lo, float *hi);

static float clampf(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static void put_normal(float *out, const ufbx_matrix *matrix, ufbx_vec3 normal) {
    ufbx_vec3 n = ufbx_transform_direction(matrix, normal);
    double length = sqrt(n.x * n.x + n.y * n.y + n.z * n.z);
    if (!(length > 0.0)) {
        length = 1.0;
    }
    out[0] = (float)(n.x / length);
    out[1] = (float)(n.y / length);
    out[2] = (float)(n.z / length);
}

// ---------------------------------------------------------------- load

// Dominant influence of a logical vertex: ufbx sorts each vertex's
// weights by decreasing weight, so the first entry is the answer.
static void dominant_weight(const ufbx_skin_deformer *skin, int32_t bone_base, size_t vertex,
                            int32_t *out_bone, float *out_weight) {
    *out_bone = -1;
    *out_weight = 0.0f;
    if (!skin || vertex >= skin->vertices.count) {
        return;
    }
    ufbx_skin_vertex sv = skin->vertices.data[vertex];
    if (sv.num_weights == 0) {
        return;
    }
    ufbx_skin_weight sw = skin->weights.data[sv.weight_begin];
    *out_bone = bone_base + (int32_t)sw.cluster_index;
    *out_weight = (float)sw.weight;
}

// Channel row per material: what the inspector's MATERIAL CHANNELS
// section paints. ufbx normalizes Phong/Lambert/Stingray/glTF
// materials into the same pbr map set, so classic FBX materials
// still answer for metalness and roughness.
static void fill_material(float *row, const ufbx_material *mat) {
    const ufbx_material_pbr_maps *p = &mat->pbr;
    const ufbx_material_fbx_maps *f = &mat->fbx;

    // Some exports (Maya's aiStandardSurface, notably) leave the pbr
    // base black or zero-weighted while the classic lambert half still
    // carries the real color. A dead pbr base falls back to it.
    ufbx_vec3 base = p->base_color.value_vec3;
    double base_w = p->base_factor.has_value ? p->base_factor.value_real : 1.0;
    int base_dead = base_w == 0.0 || (base.x == 0 && base.y == 0 && base.z == 0);
    if (base_dead && f->diffuse_color.has_value) {
        base = f->diffuse_color.value_vec3;
        double dw = f->diffuse_factor.has_value ? f->diffuse_factor.value_real : 1.0;
        if (dw > 0) {
            base.x *= dw;
            base.y *= dw;
            base.z *= dw;
        }
    }
    row[0] = (float)base.x;
    row[1] = (float)base.y;
    row[2] = (float)base.z;
    row[3] = (float)p->metalness.value_real;
    row[4] = (float)p->roughness.value_real;
    // The emission color means nothing without its weight: Arnold
    // defaults the color to white with the weight at zero.
    double em_w = p->emission_factor.has_value ? p->emission_factor.value_real : 1.0;
    row[5] = (float)(p->emission_color.value_vec3.x * em_w);
    row[6] = (float)(p->emission_color.value_vec3.y * em_w);
    row[7] = (float)(p->emission_color.value_vec3.z * em_w);
    row[8] = (float)p->specular_color.value_vec3.x;
    row[9] = (float)p->specular_color.value_vec3.y;
    row[10] = (float)p->specular_color.value_vec3.z;
    row[11] = (float)p->opacity.value_real;
    for (int i = 0; i < FBX_MAT_FLOATS; i++) {
        row[i] = clampf(row[i], 0.0f, 1.0f);
    }
}

// Borrowed paths and sampling metadata; the caller resolves only archive entries.

const char *fbx_material_name(fbx_scene *s, int32_t material) {
    if (!s || material < 0 || material >= s->model.num_mats) {
        return "";
    }
    return s->scene->materials.data[material]->name.data;
}

static const ufbx_texture *file_texture(const ufbx_texture *tex) {
    for (int depth = 0; tex && depth < FBX_MAX_LAYERS; depth++) {
        if (tex->type == UFBX_TEXTURE_FILE) {
            return tex;
        }
        if (tex->type == UFBX_TEXTURE_LAYERED && tex->layers.count == 1) {
            tex = tex->layers.data[0].texture;
        } else if (tex->type == UFBX_TEXTURE_SHADER && tex->shader &&
                   tex->shader->main_texture_output_index == 0) {
            tex = tex->shader->main_texture;
        } else {
            return NULL;
        }
    }
    return NULL;
}

static int blend_supported(ufbx_blend_mode mode) {
    switch (mode) {
    case UFBX_BLEND_TRANSLUCENT:
    case UFBX_BLEND_ADDITIVE:
    case UFBX_BLEND_MULTIPLY:
    case UFBX_BLEND_MULTIPLY_2X:
    case UFBX_BLEND_OVER:
    case UFBX_BLEND_REPLACE:
    case UFBX_BLEND_DARKEN:
    case UFBX_BLEND_LINEAR_BURN:
    case UFBX_BLEND_LIGHTEN:
    case UFBX_BLEND_SCREEN:
    case UFBX_BLEND_LINEAR_DODGE:
    case UFBX_BLEND_HARD_LIGHT:
    case UFBX_BLEND_DIFFERENCE:
    case UFBX_BLEND_EXCLUSION:
    case UFBX_BLEND_SUBTRACT:
    case UFBX_BLEND_OVERLAY:
        return 1;
    default:
        return 0;
    }
}

static int fill_texture(fbx_texture_info *out, const ufbx_texture *source, ufbx_blend_mode blend,
                        double alpha) {
    const ufbx_texture *tex = file_texture(source);
    if (!tex) {
        return 0;
    }
    memset(out, 0, sizeof(*out));
    out->path = tex->relative_filename.length ? tex->relative_filename.data : tex->filename.data;
    out->uv[0] = (float)tex->uv_to_texture.m00;
    out->uv[1] = (float)tex->uv_to_texture.m01;
    out->uv[2] = (float)tex->uv_to_texture.m03;
    out->uv[3] = (float)tex->uv_to_texture.m10;
    out->uv[4] = (float)tex->uv_to_texture.m11;
    out->uv[5] = (float)tex->uv_to_texture.m13;
    out->clamp_u = tex->wrap_u == UFBX_WRAP_CLAMP;
    out->clamp_v = tex->wrap_v == UFBX_WRAP_CLAMP;
    out->blend = (int32_t)blend;
    out->alpha = clampf((float)alpha, 0.0f, 1.0f);
    for (int i = 0; i < 4; i++) {
        out->tint[i] = 1.0f;
    }
    return out->path && out->path[0];
}

static int32_t fill_layers(fbx_texture_info *out, const ufbx_texture *tex) {
    if (tex->type != UFBX_TEXTURE_LAYERED) {
        return fill_texture(out, tex, UFBX_BLEND_REPLACE, 1.0) ? 1 : -1;
    }
    size_t first = 0;
    for (size_t i = 0; i < tex->layers.count; i++) {
        const ufbx_texture_layer *layer = &tex->layers.data[i];
        if (layer->blend_mode == UFBX_BLEND_REPLACE && layer->alpha >= 1.0) {
            first = i;
        }
    }
    int32_t count = 0;
    for (size_t i = first; i < tex->layers.count; i++) {
        const ufbx_texture_layer *layer = &tex->layers.data[i];
        if (layer->alpha <= 0.0) {
            continue;
        }
        if (count == FBX_MAX_LAYERS || (count > 0 && !blend_supported(layer->blend_mode)) ||
            !fill_texture(&out[count], layer->texture, layer->blend_mode, layer->alpha)) {
            return -1;
        }
        count++;
    }
    return count ? count : -1;
}

int32_t fbx_texture_of(fbx_scene *s, int32_t material, int32_t channel,
                       fbx_texture_info out[FBX_MAX_LAYERS]) {
    if (!s || material < 0 || material >= s->model.num_mats || channel < 0 ||
        channel >= FBX_CHANNEL_COUNT) {
        return 0;
    }
    const ufbx_material *m = s->scene->materials.data[material];
    const ufbx_material_map *maps[] = {&m->pbr.base_color,     &m->pbr.metalness,
                                       &m->pbr.roughness,      &m->pbr.emission_color,
                                       &m->pbr.specular_color, &m->pbr.normal_map};
    const ufbx_material_map *fallback[] = {
        &m->fbx.diffuse_color, NULL, NULL, &m->fbx.emission_color, &m->fbx.specular_color,
        &m->fbx.normal_map};
    const ufbx_material_map *map = maps[channel];
    if (!map->texture && fallback[channel]) {
        map = fallback[channel];
    }
    if (!map->texture) {
        return 0;
    }
    if (!map->texture_enabled || map->feature_disabled) {
        return -1;
    }
    int32_t count = fill_layers(out, map->texture);
    if (count < 0) {
        return -1;
    }
    if (map->has_value && channel != FBX_NORMAL) {
        for (int i = 0; i < 3; i++) {
            out->tint[i] = (float)map->value_vec3.v[map->value_components == 1 ? 0 : i];
        }
    }
    const ufbx_material_map *factor = NULL;
    if (channel == FBX_BASE_COLOR) {
        factor = map == &m->fbx.diffuse_color ? &m->fbx.diffuse_factor : &m->pbr.base_factor;
    } else if (channel == FBX_EMISSION) {
        factor = map == &m->fbx.emission_color ? &m->fbx.emission_factor : &m->pbr.emission_factor;
    } else if (channel == FBX_SPECULAR) {
        factor = map == &m->fbx.specular_color ? &m->fbx.specular_factor : &m->pbr.specular_factor;
    }
    if (factor && factor->has_value) {
        for (int i = 0; i < 3; i++) {
            out->tint[i] *= (float)factor->value_real;
        }
    }
    return count;
}

static void fbx_free_arrays(fbx_scene *s) {
    free(s->model.pos);
    free(s->model.nrm);
    free(s->model.uv);
    free(s->model.bone);
    free(s->model.weight);
    free(s->model.mat);
    free(s->model.mats);
    free(s->geo);
    free(s->geo_nrm);
    free(s->vidx);
    free(s->tripart);
    free(s->parts);
    free(s->clusters);
    free(s->world);
    free(s->world_done);
}

fbx_scene *fbx_open(const void *data, size_t len) {
    ufbx_load_opts opts = {0};
    // Y-up right-handed metres, matching the viewer's own axes, and
    // no external or embedded content: texture bytes are resolved
    // separately from the containing archive, never the filesystem.
    opts.target_axes = ufbx_axes_right_handed_y_up;
    opts.target_unit_meters = 1.0f;
    opts.generate_missing_normals = true;
    opts.load_external_files = false;
    opts.ignore_embedded = true;

    ufbx_error error;
    ufbx_scene *scene = ufbx_load_memory(data, len, &opts, &error);
    if (!scene) {
        return NULL;
    }
    if (scene->nodes.count > FBX_MAX_ITEMS || scene->materials.count > FBX_MAX_ITEMS ||
        scene->anim_stacks.count > FBX_MAX_ITEMS || scene->skin_clusters.count > FBX_MAX_ITEMS) {
        ufbx_free_scene(scene);
        return NULL;
    }

    fbx_scene *s = (fbx_scene *)calloc(1, sizeof(fbx_scene));
    if (!s) {
        ufbx_free_scene(scene);
        return NULL;
    }
    s->scene = scene;

    // Pass 1: collect mesh instances, count triangles and clusters.
    size_t ntri = 0;
    size_t cluster_capacity = 0;
    int32_t nclusters = 0;
    for (size_t i = 0; i < scene->nodes.count; i++) {
        ufbx_node *node = scene->nodes.data[i];
        if (node->is_root || !node->mesh) {
            continue;
        }
        ntri += node->mesh->num_triangles;
        if (node->mesh->skin_deformers.count > 0) {
            cluster_capacity += node->mesh->skin_deformers.data[0]->clusters.count;
        }
        if (ntri > FBX_MAX_TRIS || cluster_capacity > FBX_MAX_ITEMS) {
            break;
        }
    }
    if (ntri == 0 || ntri > FBX_MAX_TRIS || cluster_capacity > FBX_MAX_ITEMS) {
        ufbx_free_scene(scene);
        free(s);
        return NULL;
    }

    s->parts = (fbx_part *)calloc(scene->nodes.count, sizeof(fbx_part));
    s->clusters = (ufbx_skin_cluster **)calloc(cluster_capacity + 1, sizeof(ufbx_skin_cluster *));
    if (!s->parts || !s->clusters) {
        fbx_free_arrays(s);
        ufbx_free_scene(scene);
        free(s);
        return NULL;
    }

    for (size_t i = 0; i < scene->nodes.count; i++) {
        ufbx_node *node = scene->nodes.data[i];
        if (node->is_root || !node->mesh) {
            continue;
        }
        fbx_part *part = &s->parts[s->num_parts++];
        part->node = node;
        part->mesh = node->mesh;
        part->bone_base = nclusters;
        if (node->mesh->skin_deformers.count > 0) {
            part->skin = node->mesh->skin_deformers.data[0];
            for (size_t c = 0; c < part->skin->clusters.count; c++) {
                s->clusters[nclusters++] = part->skin->clusters.data[c];
            }
        }
    }
    s->num_clusters = nclusters;

    // Pass 2: triangulate into the flat arrays.
    fbx_model *m = &s->model;
    m->num_tris = (int32_t)ntri;
    m->num_bones = nclusters;
    m->num_anims = (int32_t)scene->anim_stacks.count;
    m->num_mats = (int32_t)scene->materials.count;
    m->pos = (float *)calloc(ntri * 9, sizeof(float));
    m->nrm = (float *)calloc(ntri * 9, sizeof(float));
    m->uv = (float *)calloc(ntri * 6, sizeof(float));
    m->bone = (int32_t *)calloc(ntri * 3, sizeof(int32_t));
    m->weight = (float *)calloc(ntri * 3, sizeof(float));
    m->mat = (int32_t *)calloc(ntri, sizeof(int32_t));
    m->mats = (float *)calloc((size_t)(m->num_mats + 1) * FBX_MAT_FLOATS, sizeof(float));
    s->geo = (float *)calloc(ntri * 9, sizeof(float));
    s->geo_nrm = (float *)calloc(ntri * 9, sizeof(float));
    s->vidx = (int32_t *)calloc(ntri * 3, sizeof(int32_t));
    s->tripart = (int32_t *)calloc(ntri, sizeof(int32_t));
    s->world = (ufbx_matrix *)calloc(scene->nodes.count + 1, sizeof(ufbx_matrix));
    s->world_done = (uint8_t *)calloc(scene->nodes.count + 1, 1);
    if (!m->pos || !m->nrm || !m->uv || !m->bone || !m->weight || !m->mat || !m->mats || !s->geo ||
        !s->geo_nrm || !s->vidx || !s->tripart || !s->world || !s->world_done) {
        fbx_free_arrays(s);
        ufbx_free_scene(scene);
        free(s);
        return NULL;
    }

    for (int32_t i = 0; i < m->num_mats; i++) {
        fill_material(&m->mats[(size_t)i * FBX_MAT_FLOATS], scene->materials.data[i]);
    }

    size_t tri = 0;
    for (int32_t pi = 0; pi < s->num_parts; pi++) {
        fbx_part *part = &s->parts[pi];
        ufbx_mesh *mesh = part->mesh;
        ufbx_matrix geo_to_world = part->node->geometry_to_world;
        ufbx_matrix nrm_matrix = ufbx_matrix_for_normals(&geo_to_world);

        uint32_t *corners = (uint32_t *)malloc(mesh->max_face_triangles * 3 * sizeof(uint32_t));
        if (!corners) {
            continue;
        }
        for (size_t f = 0; f < mesh->faces.count; f++) {
            ufbx_face face = mesh->faces.data[f];
            uint32_t tris =
                ufbx_triangulate_face(corners, mesh->max_face_triangles * 3, mesh, face);
            int32_t material = -1;
            if (f < mesh->face_material.count) {
                uint32_t local = mesh->face_material.data[f];
                if (local < mesh->materials.count && mesh->materials.data[local]) {
                    material = (int32_t)mesh->materials.data[local]->typed_id;
                }
            }

            for (uint32_t t = 0; t < tris; t++) {
                if (tri >= ntri) {
                    break; // num_triangles is a promise; don't trust it blindly
                }
                s->tripart[tri] = pi;
                m->mat[tri] = material;

                for (int k = 0; k < 3; k++) {
                    uint32_t ix = corners[t * 3 + k];
                    size_t at = tri * 9 + (size_t)k * 3;

                    ufbx_vec3 p = ufbx_get_vertex_vec3(&mesh->vertex_position, ix);
                    s->geo[at] = (float)p.x;
                    s->geo[at + 1] = (float)p.y;
                    s->geo[at + 2] = (float)p.z;
                    ufbx_vec3 wp = ufbx_transform_position(&geo_to_world, p);
                    m->pos[at] = (float)wp.x;
                    m->pos[at + 1] = (float)wp.y;
                    m->pos[at + 2] = (float)wp.z;

                    ufbx_vec3 n = {.x = 0, .y = 0, .z = 1};
                    if (mesh->vertex_normal.exists) {
                        n = ufbx_get_vertex_vec3(&mesh->vertex_normal, ix);
                    }
                    s->geo_nrm[at] = (float)n.x;
                    s->geo_nrm[at + 1] = (float)n.y;
                    s->geo_nrm[at + 2] = (float)n.z;
                    put_normal(&m->nrm[at], &nrm_matrix, n);

                    size_t corner = tri * 3 + (size_t)k;
                    if (mesh->vertex_uv.exists) {
                        ufbx_vec2 uv = ufbx_get_vertex_vec2(&mesh->vertex_uv, ix);
                        m->uv[corner * 2] = (float)uv.x;
                        m->uv[corner * 2 + 1] = (float)uv.y;
                        m->has_uv = 1;
                    }

                    uint32_t vertex = mesh->vertex_indices.data[ix];
                    s->vidx[corner] = (int32_t)vertex;
                    dominant_weight(part->skin, part->bone_base, vertex, &m->bone[corner],
                                    &m->weight[corner]);
                    if (part->skin) {
                        m->has_skin = 1;
                    }
                }
                tri++;
            }
        }
        free(corners);
    }
    m->num_tris = (int32_t)tri;

    // Unit-sphere fit over the rest pose, the same normalization the
    // STL/OBJ path applies in Odin, widened to hold every sampled
    // animation pose so playback stays inside the tile.
    float lo[3] = {INFINITY, INFINITY, INFINITY};
    float hi[3] = {-INFINITY, -INFINITY, -INFINITY};
    for (size_t i = 0; i < (size_t)m->num_tris * 3; i++) {
        for (int a = 0; a < 3; a++) {
            float v = m->pos[i * 3 + a];
            lo[a] = v < lo[a] ? v : lo[a];
            hi[a] = v > hi[a] ? v : hi[a];
        }
    }
    fit_animation(s, lo, hi);
    for (size_t i = 0; i < (size_t)m->num_tris * 3; i++) {
        for (int a = 0; a < 3; a++) {
            m->pos[i * 3 + a] = (m->pos[i * 3 + a] - s->center[a]) / s->radius;
        }
    }

    return s;
}

const fbx_model *fbx_model_of(fbx_scene *s) {
    return s ? &s->model : NULL;
}

// ------------------------------------------------------------ animation

const char *fbx_anim_name(fbx_scene *s, int32_t index) {
    if (!s || index < 0 || (size_t)index >= s->scene->anim_stacks.count) {
        return "";
    }
    return s->scene->anim_stacks.data[index]->name.data;
}

double fbx_anim_begin(fbx_scene *s, int32_t index) {
    if (!s || index < 0 || (size_t)index >= s->scene->anim_stacks.count) {
        return 0.0;
    }
    return s->scene->anim_stacks.data[index]->time_begin;
}

double fbx_anim_end(fbx_scene *s, int32_t index) {
    if (!s || index < 0 || (size_t)index >= s->scene->anim_stacks.count) {
        return 0.0;
    }
    return s->scene->anim_stacks.data[index]->time_end;
}

// Node-to-world at `time`, memoized per eval. Recursive rather than a
// single ordered pass so nothing depends on scene->nodes ordering;
// bone chains are shallow, so the depth is a non-issue.
static ufbx_matrix node_world(fbx_scene *s, const ufbx_anim *anim, ufbx_node *node, double time) {
    uint32_t id = node->typed_id;
    if (s->world_done[id]) {
        return s->world[id];
    }
    // Mark before recursing: a malformed file with a parent cycle
    // then resolves to identity instead of blowing the stack.
    s->world_done[id] = 1;
    s->world[id] = ufbx_identity_matrix;

    ufbx_transform local = ufbx_evaluate_transform(anim, node, time);
    ufbx_matrix m = ufbx_transform_to_matrix(&local);
    if (node->parent) {
        ufbx_matrix parent = node_world(s, anim, node->parent, time);
        m = ufbx_matrix_mul(&parent, &m);
    }
    s->world[id] = m;
    return m;
}

// Pose the skeleton at `time` and skin into caller-owned buffers,
// each num_tris*9 floats. Returns 0 when the arguments don't fit.
int32_t fbx_eval(fbx_scene *s, int32_t anim_index, double time, float *out_pos, float *out_nrm) {
    if (!s || !out_pos || !out_nrm) {
        return 0;
    }
    if (anim_index < 0 || (size_t)anim_index >= s->scene->anim_stacks.count) {
        memcpy(out_pos, s->model.pos, (size_t)s->model.num_tris * 9 * sizeof(float));
        memcpy(out_nrm, s->model.nrm, (size_t)s->model.num_tris * 9 * sizeof(float));
        return 1;
    }
    if (!eval_raw(s, anim_index, time, out_pos, out_nrm)) {
        return 0;
    }
    // Same fit the rest pose went through, so a take can't change scale.
    for (size_t i = 0; i < (size_t)s->model.num_tris * 3; i++) {
        for (int a = 0; a < 3; a++) {
            out_pos[i * 3 + a] = (out_pos[i * 3 + a] - s->center[a]) / s->radius;
        }
    }
    return 1;
}

// Skinned world-space positions, before the unit-sphere fit; the fit
// itself is derived from these at load.
static int32_t eval_raw(fbx_scene *s, int32_t anim_index, double time, float *out_pos,
                        float *out_nrm) {

    const ufbx_anim *anim = s->scene->anim_stacks.data[anim_index]->anim;
    memset(s->world_done, 0, s->scene->nodes.count + 1);

    for (int32_t c = 0; c < s->num_clusters; c++) {
        ufbx_skin_cluster *cluster = s->clusters[c];
        if (!cluster->bone_node) {
            continue;
        }
        ufbx_matrix bone = node_world(s, anim, cluster->bone_node, time);
        cluster->geometry_to_world = ufbx_matrix_mul(&bone, &cluster->geometry_to_bone);
        cluster->geometry_to_world_transform =
            ufbx_matrix_to_transform(&cluster->geometry_to_world);
    }

    const fbx_part *part = NULL;
    ufbx_matrix static_matrix, static_normal;
    for (int32_t tri = 0; tri < s->model.num_tris; tri++) {
        if (part != &s->parts[s->tripart[tri]]) {
            part = &s->parts[s->tripart[tri]];
            ufbx_matrix node_matrix = node_world(s, anim, part->node, time);
            static_matrix = ufbx_matrix_mul(&node_matrix, &part->node->geometry_to_node);
            static_normal = ufbx_matrix_for_normals(&static_matrix);
        }

        for (int k = 0; k < 3; k++) {
            size_t at = (size_t)tri * 9 + (size_t)k * 3;
            ufbx_matrix m = static_matrix, normal_matrix = static_normal;

            const ufbx_skin_deformer *skin = part->skin;
            size_t vertex = (size_t)s->vidx[(size_t)tri * 3 + (size_t)k];
            if (skin && vertex < skin->vertices.count) {
                m = ufbx_get_skin_vertex_matrix(skin, vertex, &static_matrix);
                normal_matrix = ufbx_matrix_for_normals(&m);
            }

            ufbx_vec3 p = {.x = s->geo[at], .y = s->geo[at + 1], .z = s->geo[at + 2]};
            ufbx_vec3 wp = ufbx_transform_position(&m, p);
            out_pos[at] = (float)wp.x;
            out_pos[at + 1] = (float)wp.y;
            out_pos[at + 2] = (float)wp.z;

            ufbx_vec3 n = {.x = s->geo_nrm[at], .y = s->geo_nrm[at + 1], .z = s->geo_nrm[at + 2]};
            put_normal(&out_nrm[at], &normal_matrix, n);
        }
    }
    return 1;
}

// Widen (lo, hi) to cover the first take, sampled evenly across its
// time range, then store the final center/radius. Skipped for scenes
// with no animation or too many triangles to sample cheaply.
static void fit_animation(fbx_scene *s, float *lo, float *hi) {
    fbx_model *m = &s->model;
    if (s->scene->anim_stacks.count > 0 && m->num_tris <= FBX_FIT_MAX_TRIS) {
        float *scratch_pos = (float *)malloc((size_t)m->num_tris * 9 * sizeof(float));
        float *scratch_nrm = (float *)malloc((size_t)m->num_tris * 9 * sizeof(float));
        if (scratch_pos && scratch_nrm) {
            ufbx_anim_stack *stack = s->scene->anim_stacks.data[0];
            for (int sample = 0; sample < FBX_FIT_SAMPLES; sample++) {
                double t = stack->time_begin + (stack->time_end - stack->time_begin) *
                                                   ((double)sample / (FBX_FIT_SAMPLES - 1));
                if (!eval_raw(s, 0, t, scratch_pos, scratch_nrm)) {
                    break;
                }
                for (size_t i = 0; i < (size_t)m->num_tris * 3; i++) {
                    for (int a = 0; a < 3; a++) {
                        float v = scratch_pos[i * 3 + a];
                        lo[a] = v < lo[a] ? v : lo[a];
                        hi[a] = v > hi[a] ? v : hi[a];
                    }
                }
            }
        }
        free(scratch_pos);
        free(scratch_nrm);
    }

    float d[3];
    for (int a = 0; a < 3; a++) {
        s->center[a] = (lo[a] + hi[a]) * 0.5f;
        d[a] = hi[a] - lo[a];
    }
    s->radius = sqrtf(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]) * 0.5f;
    if (!(s->radius > 0.0f)) {
        s->radius = 1.0f;
    }
}

void fbx_close(fbx_scene *s) {
    if (!s) {
        return;
    }
    fbx_free_arrays(s);
    ufbx_free_scene(s->scene);
    free(s);
}

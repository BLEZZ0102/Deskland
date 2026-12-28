#include <math.h>
#include <string.h>
#include "effect.h"
extern void *gdk_display_get_default(void);
extern struct wl_display *gdk_wayland_display_get_wl_display(void *);
extern struct wl_compositor *gdk_wayland_display_get_wl_compositor(void *);
extern struct wl_surface *gdk_wayland_window_get_wl_surface(void *);
static struct ext_background_effect_manager_v1 *manager;
static struct wl_compositor *compositor;
static uint32_t caps;
static void capabilities(void *data,struct ext_background_effect_manager_v1 *mgr,uint32_t flags){caps=flags;}
static const struct ext_background_effect_manager_v1_listener events={capabilities};
static void global(void *data,struct wl_registry *reg,uint32_t id,const char *name,uint32_t v){
    if(!manager && !strcmp(name,ext_background_effect_manager_v1_interface.name)){
        manager=wl_registry_bind(reg,id,&ext_background_effect_manager_v1_interface,1);
        ext_background_effect_manager_v1_add_listener(manager,&events,NULL);
    }
}
static void removed(void *data,struct wl_registry *r,uint32_t id){}
static const struct wl_registry_listener registry_events={global,removed};
int supported(void){
    if(!compositor){
        void *gd=gdk_display_get_default();
        struct wl_display *d=gdk_wayland_display_get_wl_display(gd);
        compositor=gdk_wayland_display_get_wl_compositor(gd);
        if(!d||!compositor)return 0;
        struct wl_registry *r=wl_display_get_registry(d);
        wl_registry_add_listener(r,&registry_events,NULL);
        wl_display_roundtrip(d);
        wl_registry_destroy(r);
        if(manager)wl_display_roundtrip(d);
    }
    return manager && (caps&EXT_BACKGROUND_EFFECT_MANAGER_V1_CAPABILITY_BLUR);
}
void *attach(void *window,int x,int y,int w,int h,int radius){
    struct wl_surface *s=gdk_wayland_window_get_wl_surface(window);
    if(!s||!supported()||w<2*radius||h<2*radius)return NULL;
    struct ext_background_effect_surface_v1 *fx=ext_background_effect_manager_v1_get_background_effect(manager,s);
    struct wl_region *region=wl_compositor_create_region(compositor);
    wl_region_add(region,x,y+radius,w,h-2*radius);
    for(int i=0;i<radius;i++){
        double dy=radius-i-0.5;
        int pad=round(radius-sqrt(radius*radius-dy*dy));
        wl_region_add(region,x+pad,y+i,w-2*pad,1);
        wl_region_add(region,x+pad,y+h-i-1,w-2*pad,1);
    }
    ext_background_effect_surface_v1_set_blur_region(fx,region);
    wl_region_destroy(region);
    return fx;
}
void detach(struct ext_background_effect_surface_v1 *fx){
    if(fx)ext_background_effect_surface_v1_destroy(fx);
}
